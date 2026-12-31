# Talos NVIDIA 580 Secure Boot build

This pipeline builds a Talos installer for the legacy NVIDIA 580 driver branch used by Pascal GPUs (including the Quadro P2000). Talos is not pinned to a one-off release in this directory: the target release is read from `talos/topf.yaml`, which is already managed by the repository's Renovate Talos Factory datasource.

## Version policy

- **Talos:** `talos/topf.yaml → talosVersion`. Renovate proposes new Talos releases there. The build checks out the matching `siderolabs/talos` and `siderolabs/extensions` tags.
- **Packages:** the exact `PKGS` revision is read from the matching Talos source `Makefile`; the corresponding commit is checked out from the appropriate `release-X.Y` packages branch. No packages commit is independently hardcoded.
- **NVIDIA:** the proprietary 580 driver remains pinned to `580.196.07`. Updating the driver release requires changing the patcher and both official redistribution SHA-256 pins together. Do not change to an open driver for Pascal.
- **Minimum supported Talos:** 1.15.0. Newer Talos versions are selected automatically from `talos/topf.yaml`; older releases are rejected.

This deliberately separates the frequently updated Talos release from the legacy driver compatibility pin. A successful source build is not proof that a future Talos kernel remains compatible with NVIDIA 580 or ZFS; the release must pass the complete build and hardware smoke test before it is treated as deployable.

## Images and registry naming

The build uses a temporary local registry and a dedicated Buildx builder:

- Local registry: `127.0.0.1:5005` (override with `LOCAL_REGISTRY`)
- Local image namespace: `talos-nvidia-580` (override with `IMAGE_NAMESPACE`)
- TOPF installer reference: `ghcr.io/<owner>/talos-nvidia-580-installer:v<TALOS_VERSION>` (the tag is deliberately the exact Talos version)
- Commit-specific build reference: `ghcr.io/<owner>/talos-nvidia-580-installer:<talos-version>-nvidia580-<commit>`

The version-tagged image is referenced by `talos/node/k8s-0/10-node.yaml` in its `UnattendedInstallConfig`. Renovate keeps that image tag aligned with `talos/topf.yaml: talosVersion`. The build itself never runs `talosctl upgrade`, `topf upgrade`, or applies machine configuration.

## Build locally

From the repository root or Home Ops devcontainer:

```bash
just nvidia-580-test
just nvidia-580-build
```

Required tools: Docker Engine with Buildx, Git, Make, Python 3, curl, and standard coreutils. Allow at least 50 GB of free disk space; package, kernel, and NVIDIA builds are large.

To publish manually, authenticate to GHCR and run:

```bash
GHCR_USERNAME=<github-owner> GHCR_TOKEN=<token-with-package-write> PUBLISH_IMAGE=true just nvidia-580-build
```

The build writes the installer tar and metadata to `talos/nvidia-580/artifacts/`. These outputs are build artifacts and should not be committed.

## Automated updates and publishing

The repository's Renovate custom datasource proposes the same Talos release for both `talos/topf.yaml: talosVersion` and the custom installer tag in `talos/node/k8s-0/10-node.yaml`. Those changes are grouped into one update; after it is merged to `main`:

1. The workflow runs unit tests and shell syntax checks.
2. It checks out the matching Talos and extensions tags and the exact packages revision referenced by Talos.
3. It patches the upstream NVIDIA proprietary package/extension recipes to use the pinned 580 driver, verifies NVIDIA archive SHA-256 values, and calculates the required SHA-512 values.
4. It builds the Talos kernel, NVIDIA module, ZFS module, extensions, installer base, and imager.
5. It assembles the Secure Boot installer, then publishes it to GHCR with the exact Talos version tag TOPF requires and a second commit-specific tag for traceability.
6. It uploads the installer tar and build metadata as a GitHub Actions artifact.

The version tag is what TOPF consumes; the commit-specific build tag is retained for audit and rollback. TOPF compares the Talos version in the image tag with the version running on the node. It will not roll out a replacement image for the same Talos version just because its contents changed. Wait for the GitHub Actions build-and-publish workflow to finish successfully before running the existing `topf upgrade`/`just upgrade` task; the Renovate PR can update the desired image reference before the new image has been published. The cluster already renders GHCR registry credentials through `talos/all/90-registry-auth.yaml.tpl`.

Renovate pull requests run the test job. Publishing happens after the Renovate change is merged to `main`, never from an untrusted pull request. A failed build does not publish a new installer tag.

## Secure Boot and validation

- Existing UKI signing material is required; the script generates a PCR signing key if one is missing. Keep signing keys private and persistent if PCR trust must remain stable between builds.
- The proprietary NVIDIA kernel module, Talos kernel, and ZFS module are built as a matched set.
- The GPU Operator remains responsible for installing the NVIDIA Container Toolkit inside Kubernetes. The Talos NVIDIA userspace extension supplies the matching driver userspace components; it is not the container toolkit.
- CI success proves compilation and packaging, not that the physical Quadro P2000 initializes correctly or that the machine's Secure Boot trust configuration accepts the image.
- Review the published artifact and perform a controlled hardware smoke test before upgrading the node. Keep a known-good installer available for rollback.

## Upstream references

- [Talos custom kernel builds](https://docs.siderolabs.com/talos/build-and-extend-talos/custom-images-and-development/customizing-the-kernel)
- [Talos system extensions](https://docs.siderolabs.com/talos/build-and-extend-talos/custom-images-and-development/building-a-system-extension)
- [NVIDIA 580.196.07 redistribution manifest](https://developer.download.nvidia.com/compute/nvidia-driver/redist/redistrib_580.196.07.json)
