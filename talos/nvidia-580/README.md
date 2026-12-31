# Talos 1.15.0 NVIDIA 580 build

This directory contains an experimental, reproducible build pipeline for a custom Talos 1.15.0 Secure Boot installer that carries the proprietary NVIDIA 580.196.07 driver for the Quadro P2000.

## Why this exists

The official Talos 1.15.0 Image Factory catalog no longer publishes the proprietary NVIDIA LTS extension. Its LTS extension is the open 620 branch. The P2000 requires the proprietary driver family, so this pipeline adapts the official Talos 1.15.0 package and extension recipes to NVIDIA 580.196.07.

The driver archive SHA-256 values are taken from NVIDIA's official redistribution manifest:

- NVIDIA 580.196.07 manifest: https://developer.download.nvidia.com/compute/nvidia-driver/redist/redistrib_580.196.07.json
- AMD64 archive SHA-256: `8e2e71cc51a366331b7318b9b1d9d516918d1f46949baf722882ac77b7264df2`
- ARM64 archive SHA-256: `0e88699e3fd99d9ea082a18d646553cbb3247220a54a868338e7df1a1e6aef1f`

The NVIDIA EULA applies to the proprietary driver. Building or distributing the image is your responsibility under that license.

## What is built

1. A Talos 1.15.0 kernel package and the NVIDIA proprietary kernel module package, using the same build-generated module-signing key.
2. A ZFS kernel module package against that same kernel.
3. The proprietary NVIDIA 580 kernel extension.
4. The matching NVIDIA 580 userspace extension (driver libraries and persistence daemon). This is **not** the NVIDIA Container Toolkit.
5. The official AMD microcode extension is reused unchanged.
6. A Talos 1.15.0 Secure Boot installer using the custom kernel and extensions.

The GPU Operator remains responsible for installing the NVIDIA Container Toolkit in Kubernetes.

## Prerequisites

- Linux/amd64 build host with Docker Engine, Docker Buildx, Git, Make, Python 3 and curl.
- Docker daemon access from the Home Ops devcontainer.
- At least 50 GB free disk space and sufficient RAM; kernel and NVIDIA source builds are large.
- Network access to GitHub, GHCR and NVIDIA's public redistribution server.
- For publishing, a GHCR token with package write access.

The build uses:
- Talos source tag `v1.15.0`
- Extensions source tag `v1.15.0`
- Packages source commit `5d965caf48f547123b3fa4932cd29be6f9aae35b` (the exact packages revision pinned by Talos 1.15.0 is `v1.15.0-11-g5d965ca`)

## Run from the Home Ops devcontainer

From the repository root:

```bash
just nvidia-580-test
just nvidia-580-build
```

The build creates a temporary local registry at `127.0.0.1:5005`, builds the package and extension images, and writes:

```
talos/nvidia-580/artifacts/installer-amd64-secureboot.tar
```

The artifact is a Secure Boot installer. The script does not upgrade the running node.

To publish the installer to GHCR, log in to GHCR first and run:

```bash
GHCR_USERNAME=<your-github-username> PUBLISH_IMAGE=true just nvidia-580-build
```

Set `GHCR_TOKEN` in the environment to a token with `write:packages`. The published image reference is written to `talos/nvidia-580/artifacts/installer-image.txt`.

## GitHub Actions

The workflow `.github/workflows/talos-nvidia-580.yaml` runs unit/static tests on pull requests. A manual workflow dispatch can run the full build and upload the installer tar as an artifact. Publishing to GHCR is an explicit workflow input.

## Safety and validation

- This build never runs `talosctl upgrade`, `topf upgrade`, or applies configuration to a node.
- The package patcher fails closed if Sidero changes the upstream file layout or variable names.
- The NVIDIA kernel module, ZFS module and Talos kernel are built together so their signatures match.
- A successful CI build proves compilation and packaging, **not** that the physical P2000 initializes correctly. The final hardware smoke test must be done on the node after the installer has been reviewed and manually installed.
- Your node has Secure Boot enabled. Do not install an image until the resulting installer has been inspected and its Secure Boot signature/boot path verified.
- Keep the existing official schematic unchanged until the custom image is proven. The custom installer embeds the extension set directly; it is not an Image Factory schematic.

See the official guides:
- https://docs.siderolabs.com/talos/v1.15/build-and-extend-talos/custom-images-and-development/customizing-the-kernel
- https://docs.siderolabs.com/talos/v1.15/build-and-extend-talos/custom-images-and-development/building-a-system-extension
