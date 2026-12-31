#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"
WORK_DIR="${TALOS_NVIDIA_WORK_DIR:-${ROOT_DIR}/.work/talos-nvidia-580}"
REGISTRY="${LOCAL_REGISTRY:-127.0.0.1:5005}"
REGISTRY_HOST="${REGISTRY%%/*}"
USERNAME="${LOCAL_IMAGE_NAMESPACE:-home-ops}"
BUILD_TAG="${BUILD_TAG:-home-ops-v1.15.0-nvidia580-$(git -C "${ROOT_DIR}" rev-parse --short HEAD)}"
BUILDER_NAME="home-ops-talos-nvidia-580"
REGISTRY_CONTAINER="home-ops-talos-nvidia-registry"
DRIVER_VERSION="580.196.07"
PKGS_TAG="v1.15.0-11-g5d965ca"
PKGS_COMMIT="5d965caf48f547123b3fa4932cd29be6f9aae35b"
PUBLISH_IMAGE="${PUBLISH_IMAGE:-false}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

for command in docker git make python3 curl; do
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

prepare_sources() {
  mkdir -p "$WORK_DIR"
  clone_or_update https://github.com/siderolabs/pkgs.git release-1.15 "${WORK_DIR}/pkgs"
  git -C "${WORK_DIR}/pkgs" fetch --depth 1 origin "$PKGS_COMMIT"
  git -C "${WORK_DIR}/pkgs" checkout --detach "$PKGS_COMMIT"
  clone_or_update https://github.com/siderolabs/extensions.git v1.15.0 "${WORK_DIR}/extensions"
  clone_or_update https://github.com/siderolabs/talos.git v1.15.0 "${WORK_DIR}/talos"

  python3 "${SCRIPT_DIR}/patch_sources.py" \
    --pkgs "${WORK_DIR}/pkgs" \
    --extensions "${WORK_DIR}/extensions"

  grep -Eq '^[[:space:]]*nvidia_driver_production_version:[[:space:]]*580\.196\.07[[:space:]]*
    die "NVIDIA package source patch did not apply"
}

start_build_services() {
  docker rm -f "$REGISTRY_CONTAINER" >/dev/null 2>&1 || true
  docker run -d --restart=unless-stopped --name "$REGISTRY_CONTAINER" -p 5005:5000 registry:2 >/dev/null

  docker buildx rm "$BUILDER_NAME" >/dev/null 2>&1 || true
  docker buildx create \
    --name "$BUILDER_NAME" \
    --driver docker-container \
    --driver-opt network=host \
    --buildkitd-flags '--allow-insecure-entitlement security.insecure' \
    --use >/dev/null
  docker buildx inspect --bootstrap >/dev/null

  for _ in $(seq 1 30); do
    if curl -fsS "http://${REGISTRY}/v2/" >/dev/null; then return; fi
    sleep 2
  done
  die "Local registry did not become ready"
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
  local kernel_image="${REGISTRY}/${USERNAME}/kernel:${PKGS_TAG}"
  local base_installer="${REGISTRY}/${USERNAME}/installer-base:${BUILD_TAG}"

  local firmware_version zfs_version
  local pkgfile="${pkgs}/Pkgfile"
  firmware_version=$(sed -nE 's/^[[:space:]]*linux_firmware_version: ([0-9]+)$/\1/p' "$pkgfile")
  zfs_version=$(sed -nE 's/^[[:space:]]*zfs_version: ([0-9.]+)$/\1/p' "$pkgfile")
  [[ -n "$firmware_version" && -n "$zfs_version" ]] || die "Could not read pinned firmware/ZFS versions"

  log "Build Talos kernel, proprietary NVIDIA 580 module package, and ZFS module package"
  make -C "$pkgs" kernel nonfree-kmod-nvidia-production-pkg zfs-pkg \
    REGISTRY="$REGISTRY" USERNAME="$USERNAME" TAG="$PKGS_TAG" \
    PLATFORM=linux/amd64 PUSH=true

  log "Build NVIDIA 580 kernel extension, matching NVIDIA userspace extension, and ZFS extension"
  make -C "$extensions" \
    nonfree-kmod-nvidia-production nvidia-container-toolkit-production zfs \
    REGISTRY="$REGISTRY" USERNAME="$USERNAME" TAG=v1.15.0 \
    PKGS_PREFIX="${REGISTRY}/${USERNAME}" PKGS="$PKGS_TAG" \
    PLATFORM=linux/amd64 PUSH=true

  log "Build Talos 1.15.0 installer base and imager against the custom kernel"
  make -C "$talos" installer-base imager \
    REGISTRY="$REGISTRY" USERNAME="$USERNAME" TAG="$BUILD_TAG" PKGS="$PKGS_TAG" \
    PKG_KERNEL="$kernel_image" \
    PLATFORM=linux/amd64 INSTALLER_ARCH=amd64 PUSH=true

  local nvidia_kmod_image="${REGISTRY}/${USERNAME}/nonfree-kmod-nvidia-production:${DRIVER_VERSION}-v1.15.0"
  local nvidia_userspace_image="${REGISTRY}/${USERNAME}/nvidia-container-toolkit-production:${DRIVER_VERSION}"
  local zfs_image="${REGISTRY}/${USERNAME}/zfs:${zfs_version}-v1.15.0"
  local amd_ucode_image="ghcr.io/siderolabs/amd-ucode:${firmware_version}"

  for image in "$nvidia_kmod_image" "$nvidia_userspace_image" "$zfs_image" "$amd_ucode_image"; do
    docker buildx imagetools inspect "$image" >/dev/null ||
      die "Expected extension image is not available: $image"
  done

  log "Build Secure Boot installer with the custom kernel and extensions"
  make -C "$talos" image-secureboot-installer \
    REGISTRY="$REGISTRY" USERNAME="$USERNAME" TAG="$BUILD_TAG" PKGS="$PKGS_TAG" \
    IMAGE_TAG_IN="$BUILD_TAG" IMAGE_TAG_OUT="$BUILD_TAG" \
    PKG_KERNEL="$kernel_image" \
    PLATFORM=linux/amd64 INSTALLER_ARCH=amd64 \
    IMAGER_ARGS="--base-installer-image ${base_installer} --system-extension-image ${amd_ucode_image} --system-extension-image ${zfs_image} --system-extension-image ${nvidia_kmod_image} --system-extension-image ${nvidia_userspace_image}"

  local installer_tar="${talos}/_out/installer-amd64-secureboot.tar"
  [[ -s "$installer_tar" ]] || die "Secure Boot installer tar was not produced: $installer_tar"
  mkdir -p "${ROOT_DIR}/talos/nvidia-580/artifacts"
  cp "$installer_tar" "${ROOT_DIR}/talos/nvidia-580/artifacts/installer-amd64-secureboot.tar"
  printf '%s\n' "$BUILD_TAG" > "${ROOT_DIR}/talos/nvidia-580/artifacts/build-tag.txt"
  printf '%s\n' "$kernel_image" > "${ROOT_DIR}/talos/nvidia-580/artifacts/kernel-image.txt"

  if [[ "$PUBLISH_IMAGE" == "true" ]]; then
    [[ -n "${GHCR_USERNAME:-}" && -n "${GHCR_TOKEN:-}" ]] || die "Set GHCR_USERNAME and GHCR_TOKEN to publish"
    printf '%s' "$GHCR_TOKEN" | docker login ghcr.io --username "$GHCR_USERNAME" --password-stdin
    local loaded_image
    loaded_image="$(docker load --input "$installer_tar" | sed -n 's/^Loaded image: //p' | tail -n 1)"
    [[ -n "$loaded_image" ]] || die "Could not determine image reference from docker load"
    local target_image="ghcr.io/${GHCR_USERNAME}/talos-installer:${BUILD_TAG}"
    docker tag "$loaded_image" "$target_image"
    docker push "$target_image"
    printf '%s\n' "$target_image" > "${ROOT_DIR}/talos/nvidia-580/artifacts/installer-image.txt"
    log "Published $target_image"
  fi

  log "Build complete. Installer artifact: talos/nvidia-580/artifacts/installer-amd64-secureboot.tar"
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
 "${WORK_DIR}/pkgs/Pkgfile" ||
    die "NVIDIA package source patch did not apply"
}

start_build_services() {
  docker rm -f "$REGISTRY_CONTAINER" >/dev/null 2>&1 || true
  docker run -d --restart=unless-stopped --name "$REGISTRY_CONTAINER" -p 5005:5000 registry:2 >/dev/null

  docker buildx rm "$BUILDER_NAME" >/dev/null 2>&1 || true
  docker buildx create \
    --name "$BUILDER_NAME" \
    --driver docker-container \
    --driver-opt network=host \
    --buildkitd-flags '--allow-insecure-entitlement security.insecure' \
    --use >/dev/null
  docker buildx inspect --bootstrap >/dev/null

  for _ in $(seq 1 30); do
    if curl -fsS "http://${REGISTRY}/v2/" >/dev/null; then return; fi
    sleep 2
  done
  die "Local registry did not become ready"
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
  local kernel_image="${REGISTRY}/${USERNAME}/kernel:${PKGS_TAG}"
  local base_installer="${REGISTRY}/${USERNAME}/installer-base:${BUILD_TAG}"

  local firmware_version zfs_version
  firmware_version="$(sed -nE 's/^[[:space:]]*linux_firmware_version: ([0-9]+)$/\1/p' "${pkgs}/Pkgfile")"
  zfs_version="$(sed -nE 's/^[[:space:]]*zfs_version: ([0-9.]+)$/\1/p' "${pkgs}/Pkgfile")"
  [[ -n "$firmware_version" && -n "$zfs_version" ]] || die "Could not read pinned firmware/ZFS versions"

  log "Build Talos kernel, proprietary NVIDIA 580 module package, and ZFS module package"
  make -C "$pkgs" kernel nonfree-kmod-nvidia-production-pkg zfs-pkg \
    REGISTRY="$REGISTRY" USERNAME="$USERNAME" TAG="$PKGS_TAG" \
    PLATFORM=linux/amd64 PUSH=true

  log "Build NVIDIA 580 kernel extension, matching NVIDIA userspace extension, and ZFS extension"
  make -C "$extensions" \
    nonfree-kmod-nvidia-production nvidia-container-toolkit-production zfs \
    REGISTRY="$REGISTRY" USERNAME="$USERNAME" TAG=v1.15.0 \
    PKGS_PREFIX="${REGISTRY}/${USERNAME}" PKGS="$PKGS_TAG" \
    PLATFORM=linux/amd64 PUSH=true

  log "Build Talos 1.15.0 installer base and imager against the custom kernel"
  make -C "$talos" installer-base imager \
    REGISTRY="$REGISTRY" USERNAME="$USERNAME" TAG="$BUILD_TAG" PKGS="$PKGS_TAG" \
    PKG_KERNEL="$kernel_image" \
    PLATFORM=linux/amd64 INSTALLER_ARCH=amd64 PUSH=true

  local nvidia_kmod_image="${REGISTRY}/${USERNAME}/nonfree-kmod-nvidia-production:${DRIVER_VERSION}-v1.15.0"
  local nvidia_userspace_image="${REGISTRY}/${USERNAME}/nvidia-container-toolkit-production:${DRIVER_VERSION}"
  local zfs_image="${REGISTRY}/${USERNAME}/zfs:${zfs_version}-v1.15.0"
  local amd_ucode_image="ghcr.io/siderolabs/amd-ucode:${firmware_version}"

  for image in "$nvidia_kmod_image" "$nvidia_userspace_image" "$zfs_image" "$amd_ucode_image"; do
    docker buildx imagetools inspect "$image" >/dev/null ||
      die "Expected extension image is not available: $image"
  done

  log "Build Secure Boot installer with the custom kernel and extensions"
  make -C "$talos" image-secureboot-installer \
    REGISTRY="$REGISTRY" USERNAME="$USERNAME" TAG="$BUILD_TAG" PKGS="$PKGS_TAG" \
    IMAGE_TAG_IN="$BUILD_TAG" IMAGE_TAG_OUT="$BUILD_TAG" \
    PKG_KERNEL="$kernel_image" \
    PLATFORM=linux/amd64 INSTALLER_ARCH=amd64 \
    IMAGER_ARGS="--base-installer-image ${base_installer} --system-extension-image ${amd_ucode_image} --system-extension-image ${zfs_image} --system-extension-image ${nvidia_kmod_image} --system-extension-image ${nvidia_userspace_image}"

  local installer_tar="${talos}/_out/installer-amd64-secureboot.tar"
  [[ -s "$installer_tar" ]] || die "Secure Boot installer tar was not produced: $installer_tar"
  mkdir -p "${ROOT_DIR}/talos/nvidia-580/artifacts"
  cp "$installer_tar" "${ROOT_DIR}/talos/nvidia-580/artifacts/installer-amd64-secureboot.tar"
  printf '%s\n' "$BUILD_TAG" > "${ROOT_DIR}/talos/nvidia-580/artifacts/build-tag.txt"
  printf '%s\n' "$kernel_image" > "${ROOT_DIR}/talos/nvidia-580/artifacts/kernel-image.txt"

  if [[ "$PUBLISH_IMAGE" == "true" ]]; then
    [[ -n "${GHCR_USERNAME:-}" && -n "${GHCR_TOKEN:-}" ]] || die "Set GHCR_USERNAME and GHCR_TOKEN to publish"
    printf '%s' "$GHCR_TOKEN" | docker login ghcr.io --username "$GHCR_USERNAME" --password-stdin
    local loaded_image
    loaded_image="$(docker load --input "$installer_tar" | sed -n 's/^Loaded image: //p' | tail -n 1)"
    [[ -n "$loaded_image" ]] || die "Could not determine image reference from docker load"
    local target_image="ghcr.io/${GHCR_USERNAME}/talos-installer:${BUILD_TAG}"
    docker tag "$loaded_image" "$target_image"
    docker push "$target_image"
    printf '%s\n' "$target_image" > "${ROOT_DIR}/talos/nvidia-580/artifacts/installer-image.txt"
    log "Published $target_image"
  fi

  log "Build complete. Installer artifact: talos/nvidia-580/artifacts/installer-amd64-secureboot.tar"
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
