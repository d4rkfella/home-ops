#!/usr/bin/env python3
"""Patch the pinned Talos 1.15.0 source trees to build NVIDIA 580.196.07."""

from __future__ import annotations

import argparse
import re
from pathlib import Path

DRIVER_VERSION = "580.196.07"
AMD64_SHA256 = "8e2e71cc51a366331b7318b9b1d9d516918d1f46949baf722882ac77b7264df2"
ARM64_SHA256 = "0e88699e3fd99d9ea082a18d646553cbb3247220a54a868338e7df1a1e6aef1f"


def replace_line(path: Path, key: str, value: str) -> None:
    text = path.read_text()
    pattern = re.compile(rf"(?m)^(\s*{re.escape(key)}:\s*).*$")
    updated, count = pattern.subn(lambda match: match.group(1) + value, text)
    if count != 1:
        raise ValueError(f"{path}: expected exactly one {key!r}, found {count}")
    path.write_text(updated)


def remove_sha512_for_driver(path: Path, variable_prefix: str) -> None:
    text = path.read_text()
    pattern = re.compile(
        rf"(?mi)^\s*sha512:\s*['\"]?\{{\{{\s*\.{re.escape(variable_prefix)}"
        r"(?:amd64|arm64)_sha512\s*\}\}['\"]?\s*\n"
    )
    updated, count = pattern.subn("", text)
    if count != 2:
        raise ValueError(f"{path}: expected to remove two NVIDIA archive sha512 entries, removed {count}")
    path.write_text(updated)


def patch(pkgs: Path, extensions: Path) -> None:
    pkgfile = pkgs / "Pkgfile"
    replace_line(pkgfile, "nvidia_driver_production_version", DRIVER_VERSION)
    replace_line(pkgfile, "nvidia_driver_production_amd64_sha256", AMD64_SHA256)
    replace_line(pkgfile, "nvidia_driver_production_arm64_sha256", ARM64_SHA256)

    remove_sha512_for_driver(
        pkgs / "nonfree/kmod-nvidia/production/pkg.yaml",
        "nvidia_driver_production_",
    )

    extension_vars = extensions / "nvidia-gpu/vars.yaml"
    replace_line(extension_vars, "NVIDIA_DRIVER_PRODUCTION_VERSION", DRIVER_VERSION)
    replace_line(extension_vars, "NVIDIA_PKGS_PRODUCTION_AMD64_SHA256", AMD64_SHA256)
    replace_line(extension_vars, "NVIDIA_PKGS_PRODUCTION_ARM64_SHA256", ARM64_SHA256)

    remove_sha512_for_driver(
        extensions / "nvidia-gpu/nvidia-container-toolkit/nvidia-pkgs/production/pkg.yaml",
        "NVIDIA_PKGS_PRODUCTION_",
    )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pkgs", type=Path, required=True)
    parser.add_argument("--extensions", type=Path, required=True)
    args = parser.parse_args()
    patch(args.pkgs, args.extensions)
    print(f"Patched Talos 1.15.0 NVIDIA proprietary driver sources to {DRIVER_VERSION}")


if __name__ == "__main__":
    main()
