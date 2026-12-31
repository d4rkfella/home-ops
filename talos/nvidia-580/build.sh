#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"
WORK_DIR="${TALOS_NVIDIA_WORK_DIR:-${ROOT_DIR}/.work/talos-nvidia-580}"

# The Talos release is sourced from talos/topf.yaml, which Renovate already updates.
TALOS_VERSION="${TALOS_VERSION:-$(awk '/^talosVersion:/ { value=$2; gsub(/["\\047]/,"",value); sub(/^v/,"",value); print value; exit }' "${ROOT_DIR}/talos/topf.yaml")}"
[[ -n "$TALOS_VERSION" ]] || { printf 'ERROR: could not read talosVersion from talos/topf.yaml\n' >&2; exit 1; }
TALOS_TAG="v${TALOS_VERSION}"
TALOS_MAJOR_MINOR="${TALOS_VERSION%.*}"
MINIMUM_TALOS_VERSION="1.15.0"
if [[ "$(printf '%s\n' "$MINIMUM_TALOS_VERSION" "$TALOS_VERSION" | sort -V | head -n1)" != "$MINIMUM_TALOS_VERSION" ]]; then
  printf 'ERROR: Talos %s is older than the supported baseline %s\n' "$TALOS_VERSION" "$MINIMUM_TALOS_VERSION" >&2
  exit 1
fi

readonly NVIDIA_DRIVER_VERSION="580.196.07"
LOCAL_REGISTRY="${LOCAL_REGISTRY:-127.0.0.1:5005}"
IMAGE_NAMESPACE="${IMAGE_NAMESPACE:-talos-nvidia-580}"
BUILD_TAG="${BUILD_TAG:-${TALOS_TAG}-nvidia580-$(git -C "${ROOT_DIR}" rev-parse --short HEAD)}"
BUILDER_NAME="talos-nvidia-buildx"
REGISTRY_CONTAINER="talos-nvidia-local-registry"
PUBLISH_IMAGE="${PUBLISH_IMAGE:-false}"
GHCR_IMAGE_NAMESPACE="${GHCR_IMAGE_NAMESPACE:-talos-nvidia-580-installer}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

for command in docker git make python3 curl sha256sum sha512sum awk sort; do
  command -v "$command" >/dev/null || die "Missing required command: $command"
done
docker buildx version >/dev/null 2>&1 || die "Docker Buildx is required"

run_tests() {
  python3 -m unittest discover -s "${SCRIPT_DIR}/tests" -v
  bash -n "${SCRIPT_DIR}/build.sh"
}

clone_or_update() {
  local repo="$1" ref="$2" directory="$3"
  if [[ ! -d "${directory}/.git" ]]; then
    git clone --depth 1 --branch "$ref" "$repo" "$directory"
  else
    git -C "$directory" fetch --depth 1 origin "$ref"
    git -C "$directory" checkout --detach FETCH_HEAD
  fi
}

read_pkgs_tag() {
  local makefile="$1"
  sed -nE 's/^PKGS[[:space:]]*\?=[[:space:]]*([^[:space:]]+).*$/\1/p' "$makefile" | head -n1
}

prepare_sources() {
  mkdir -p "$WORK_DIR"
  clone_or_update https://github.com/siderolabs/talos.git "$TALOS_TAG" "${WORK_DIR}/talos"
  clone_or_update https://github.com/siderolabs/extensions.git "$TALOS_TAG" "${WORK_DIR}/extensions"

  local pkgs_tag pkgs_commit
  pkgs_tag="$(read_pkgs_tag "${WORK_DIR}/talos/Makefile")"
  [[ -n "$pkgs_tag" ]] || die "Could not determine the pinned PKGS revision from Talos ${TALOS_TAG}/Makefile"
  [[ "$pkgs_tag" =~ -g([0-9a-f]{7,40})$ ]] || die "Unrecognized Talos PKGS revision: $pkgs_tag"
  pkgs_commit="${BASH_REMATCH[1]}"
  log "Use upstream packages revision ${pkgs_tag} (${pkgs_commit})"
  local pkgs_branch="release-${TALOS_MAJOR_MINOR}"
  if [[ ! -d "${WORK_DIR}/pkgs/.git" ]]; then
    # Keep commit history but omit blobs until the exact upstream revision is checked out.
    git clone --filter=blob:none --single-branch --branch "$pkgs_branch" \
      https://github.com/siderolabs/pkgs.git "${WORK_DIR}/pkgs"
  else
    if [[ -f "${WORK_DIR}/pkgs/.git/shallow" ]]; then
      git -C "${WORK_DIR}/pkgs" fetch --unshallow --filter=blob:none origin \
        "refs/heads/${pkgs_branch}:refs/remotes/origin/${pkgs_branch}"
    else
      git -C "${WORK_DIR}/pkgs" fetch --filter=blob:none origin \
        "refs/heads/${pkgs_branch}:refs/remotes/origin/${pkgs_branch}"
    fi
  fi
  local pkgs_full_commit
  pkgs_full_commit="$(git -C "${WORK_DIR}/pkgs" rev-parse "${pkgs_commit}^{commit}" 2>/dev/null)" ||
    die "Could not resolve Talos-pinned packages commit ${pkgs_commit} in ${pkgs_branch}"
  git -C "${WORK_DIR}/pkgs" checkout --detach "$pkgs_full_commit"

  python3 "${SCRIPT_DIR}/patch_sources.py" \
    --pkgs "${WORK_DIR}/pkgs" \
    --extensions "${WORK_DIR}/extensions"

  log "Download and verify the official NVIDIA ${NVIDIA_DRIVER_VERSION} archives"
  local checksum_dir="${WORK_DIR}/nvidia-checksums"
  mkdir -p "$checksum_dir"
  local amd64_archive="${checksum_dir}/nvidia_driver-linux-x86_64-${NVIDIA_DRIVER_VERSION}-archive.tar.xz"
  local arm64_archive="${checksum_dir}/nvidia_driver-linux-sbsa-${NVIDIA_DRIVER_VERSION}-archive.tar.xz"
  curl -fL --retry 3 "https://developer.download.nvidia.com/compute/nvidia-driver/redist/nvidia_driver/linux-x86_64/nvidia_driver-linux-x86_64-${NVIDIA_DRIVER_VERSION}-archive.tar.xz" -o "$amd64_archive"
  curl -fL --retry 3 "https://developer.download.nvidia.com/compute/nvidia-driver/redist/nvidia_driver/linux-sbsa/nvidia_driver-linux-sbsa-${NVIDIA_DRIVER_VERSION}-archive.tar.xz" -o "$arm64_archive"
  printf '%s  %s\n' "8e2e71cc51a366331b7318b9b1d9d516918d1f46949baf722882ac77b7264df2" "$amd64_archive" | sha256sum --check --status ||
    die "NVIDIA AMD64 archive failed the official SHA-256 check"
  printf '%s  %s\n' "0e88699e3fd99d9ea082a18d646553cbb3247220a54a868338e7df1a1e6aef1f" "$arm64_archive" | sha256sum --check --status ||
    die "NVIDIA ARM64 archive failed the official SHA-256 check"
  local amd64_sha512 arm64_sha512
  amd64_sha512="$(sha512sum "$amd64_archive" | awk '{print $1}')"
  arm64_sha512="$(sha512sum "$arm64_archive" | awk '{print $1}')"
  python3 "${SCRIPT_DIR}/patch_sources.py" \
    --pkgs "${WORK_DIR}/pkgs" \
    --extensions "${WORK_DIR}/extensions" \
    --amd64-sha512 "$amd64_sha512" \
    --arm64-sha512 "$arm64_sha512"

  grep -Eq "^[[:space:]]*nvidia_driver_production_version:[[:space:]]*${NVIDIA_DRIVER_VERSION//./\\.}[[:space:]]*$" "${WORK_DIR}/pkgs/Pkgfile" ||
    die "NVIDIA package source patch did not apply"
}

start_build_services() {
  docker rm -f "$REGISTRY_CONTAINER" >/dev/null 2>&1 || true
  docker run -d --restart=unless-stopped --name "$REGISTRY_CONTAINER" -p "${LOCAL_REGISTRY##*:}:5000" registry:2 >/dev/null

  docker buildx rm "$BUILDER_NAME" >/dev/null 2>&1 || true
  docker buildx create \
    --name "$BUILDER_NAME" \
    --driver docker-container \
    --driver-opt network=host \
    --buildkitd-flags '--allow-insecure-entitlement security.insecure' \
    --use >/dev/null
  docker buildx inspect --bootstrap >/dev/null

  for _ in $(seq 1 30); do
    if curl -fsS "http://${LOCAL_REGISTRY}/v2/" >/dev/null; then return; fi
    sleep 2
  done
  die "Local registry did not become ready at ${LOCAL_REGISTRY}"
}

cleanup() {
  docker buildx rm "$BUILDER_NAME" >/dev/null 2>&1 || true
  docker rm -f "$REGISTRY_CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

build_images() {
  local pkgs="${WORK_DIR}/pkgs"
  local extensions="${WORK_DIR}/extensions"
  local talos="${WORK_DIR}/talos"
  local pkgs_tag
  pkgs_tag="$(read_pkgs_tag "${talos}/Makefile")"
  local kernel_image="${LOCAL_REGISTRY}/${IMAGE_NAMESPACE}/kernel:${pkgs_tag}"
  local base_installer="${LOCAL_REGISTRY}/${IMAGE_NAMESPACE}/installer-base:${BUILD_TAG}"

  local firmware_version zfs_version
  local pkgfile="${pkgs}/Pkgfile"
  firmware_version=$(sed -nE 's/^[[:space:]]*linux_firmware_version: ([0-9]+)$/\1/p' "$pkgfile")
  zfs_version=$(sed -nE 's/^[[:space:]]*zfs_version: ([0-9.]+)$/\1/p' "$pkgfile")
  [[ -n "$firmware_version" && -n "$zfs_version" ]] || die "Could not read pinned firmware/ZFS versions from the upstream packages revision"

  log "Build Talos ${TALOS_TAG} kernel, NVIDIA ${NVIDIA_DRIVER_VERSION} module package, and ZFS module package"
  make -C "$pkgs" kernel nonfree-kmod-nvidia-production-pkg zfs-pkg \
    REGISTRY="$LOCAL_REGISTRY" USERNAME="$IMAGE_NAMESPACE" TAG="$pkgs_tag" \
    PLATFORM=linux/amd64 PUSH=true

  log "Build Talos ${TALOS_TAG} NVIDIA, userspace, and ZFS extensions"
  make -C "$extensions" \
    nonfree-kmod-nvidia-production nvidia-container-toolkit-production zfs \
    REGISTRY="$LOCAL_REGISTRY" USERNAME="$IMAGE_NAMESPACE" TAG="$TALOS_TAG" \
    PKGS_PREFIX="${LOCAL_REGISTRY}/${IMAGE_NAMESPACE}" PKGS="$pkgs_tag" \
    PLATFORM=linux/amd64 PUSH=true

  log "Build Talos ${TALOS_TAG} installer base and imager against the custom kernel"
  make -C "$talos" installer-base imager \
    REGISTRY="$LOCAL_REGISTRY" USERNAME="$IMAGE_NAMESPACE" TAG="$BUILD_TAG" PKGS="$pkgs_tag" \
    PKG_KERNEL="$kernel_image" \
    PLATFORM=linux/amd64 INSTALLER_ARCH=amd64 PUSH=true

  local nvidia_kmod_image="${LOCAL_REGISTRY}/${IMAGE_NAMESPACE}/nonfree-kmod-nvidia-production:${NVIDIA_DRIVER_VERSION}-${TALOS_TAG}"
  local nvidia_userspace_image="${LOCAL_REGISTRY}/${IMAGE_NAMESPACE}/nvidia-container-toolkit-production:${NVIDIA_DRIVER_VERSION}"
  local zfs_image="${LOCAL_REGISTRY}/${IMAGE_NAMESPACE}/zfs:${zfs_version}-${TALOS_TAG}"
  local amd_ucode_image="ghcr.io/siderolabs/amd-ucode:${firmware_version}"

  for image in "$nvidia_kmod_image" "$nvidia_userspace_image" "$zfs_image" "$amd_ucode_image"; do
    docker buildx imagetools inspect "$image" >/dev/null ||
      die "Expected extension image is not available: $image"
  done

  local secureboot_dir="${talos}/_out"
  [[ -s "${secureboot_dir}/uki-signing-key.pem" ]] ||
    die "Missing UKI signing key: ${secureboot_dir}/uki-signing-key.pem"
  [[ -s "${secureboot_dir}/uki-signing-cert.pem" ]] ||
    die "Missing UKI signing certificate: ${secureboot_dir}/uki-signing-cert.pem"

  if [[ ! -s "${secureboot_dir}/pcr-signing-key.pem" ]]; then
    log "Generate the missing Talos PCR signing key"
    make -C "$talos" talosctl
    "${secureboot_dir}/talosctl-linux-amd64" gen secureboot pcr --output "$secureboot_dir"
  fi
  [[ -s "${secureboot_dir}/pcr-signing-key.pem" ]] ||
    die "PCR signing key generation did not produce ${secureboot_dir}/pcr-signing-key.pem"

  log "Assemble the Talos ${TALOS_TAG} Secure Boot installer with NVIDIA ${NVIDIA_DRIVER_VERSION}"
  make -C "$talos" image-secureboot-installer \
    REGISTRY="$LOCAL_REGISTRY" USERNAME="$IMAGE_NAMESPACE" TAG="$BUILD_TAG" PKGS="$pkgs_tag" \
    IMAGE_TAG_IN="$BUILD_TAG" IMAGE_TAG_OUT="$BUILD_TAG" \
    PKG_KERNEL="$kernel_image" \
    PLATFORM=linux/amd64 INSTALLER_ARCH=amd64 \
    IMAGER_ARGS="--base-installer-image ${base_installer} --system-extension-image ${amd_ucode_image} --system-extension-image ${zfs_image} --system-extension-image ${nvidia_kmod_image} --system-extension-image ${nvidia_userspace_image}"

  local installer_tar="${talos}/_out/installer-amd64-secureboot.tar"
  [[ -s "$installer_tar" ]] || die "Secure Boot installer tar was not produced: $installer_tar"
  local artifact_dir="${ROOT_DIR}/talos/nvidia-580/artifacts"
  mkdir -p "$artifact_dir"
  cp "$installer_tar" "${artifact_dir}/installer-amd64-secureboot.tar"
  printf '%s\n' "$BUILD_TAG" > "${artifact_dir}/build-tag.txt"
  printf '%s\n' "$kernel_image" > "${artifact_dir}/kernel-image.txt"
  printf '%s\n' "$TALOS_VERSION" > "${artifact_dir}/talos-version.txt"
  printf '%s\n' "$NVIDIA_DRIVER_VERSION" > "${artifact_dir}/nvidia-driver-version.txt"

  if [[ "$PUBLISH_IMAGE" == "true" ]]; then
    [[ -n "${GHCR_USERNAME:-}" && -n "${GHCR_TOKEN:-}" ]] || die "Set GHCR_USERNAME and GHCR_TOKEN to publish"
    local ghcr_owner="${GHCR_USERNAME,,}"
    printf '%s' "$GHCR_TOKEN" | docker login ghcr.io --username "$GHCR_USERNAME" --password-stdin
    local loaded_image
    loaded_image="$(docker load --input "$installer_tar" | sed -n 's/^Loaded image: //p' | tail -n 1)"
    [[ -n "$loaded_image" ]] || die "Could not determine image reference from docker load"
    # TOPF expects the image tag to be exactly the Talos version.
    # Also publish a commit-specific tag for traceability and rollback.
    local release_image="ghcr.io/${ghcr_owner}/${GHCR_IMAGE_NAMESPACE}:${TALOS_TAG}"
    local build_image="ghcr.io/${ghcr_owner}/${GHCR_IMAGE_NAMESPACE}:${BUILD_TAG}"
    docker tag "$loaded_image" "$release_image"
    docker push "$release_image"
    docker tag "$loaded_image" "$build_image"
    docker push "$build_image"
    printf '%s\n' "$release_image" > "${artifact_dir}/installer-image.txt"
    printf '%s\n' "$build_image" > "${artifact_dir}/installer-build-image.txt"
    log "Published TOPF installer reference: ${release_image}"
    log "Published immutable build reference: ${build_image}"
  fi

  log "Build complete. Secure Boot installer: talos/nvidia-580/artifacts/installer-amd64-secureboot.tar"
}

case "${1:-build}" in
  test)
    run_tests
    ;;
  build)
    run_tests
    prepare_sources
    start_build_services
    build_images
    ;;
  *)
    die "Usage: $0 [test|build]"
    ;;
esac
