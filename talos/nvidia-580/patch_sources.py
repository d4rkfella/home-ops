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


def replace_sha512_variables(path: Path, amd64: str, arm64: str, prefix: str = "") -> None:
    for arch, digest in (("amd64", amd64), ("arm64", arm64)):
        if not re.fullmatch(r"[0-9a-f]{128}", digest):
            raise ValueError(f"Invalid SHA-512 digest for {arch}")
        if prefix.startswith("NVIDIA_"):
            variable_name = f"{prefix}{arch.upper()}_SHA512"
        else:
            variable_name = f"{prefix}{arch}_sha512"
        replace_line(path, variable_name, digest)


def patch(pkgs: Path, extensions: Path, amd64_sha512: str | None = None, arm64_sha512: str | None = None) -> None:
    pkgfile = pkgs / "Pkgfile"
    replace_line(pkgfile, "nvidia_driver_production_version", DRIVER_VERSION)
    replace_line(pkgfile, "nvidia_driver_production_amd64_sha256", AMD64_SHA256)
    replace_line(pkgfile, "nvidia_driver_production_arm64_sha256", ARM64_SHA256)

    extension_vars = extensions / "nvidia-gpu/vars.yaml"
    if amd64_sha512 is not None and arm64_sha512 is not None:
        replace_sha512_variables(pkgfile, amd64_sha512, arm64_sha512, "nvidia_driver_production_")
        replace_sha512_variables(extension_vars, amd64_sha512, arm64_sha512, "NVIDIA_PKGS_PRODUCTION_")
    replace_line(extension_vars, "NVIDIA_DRIVER_PRODUCTION_VERSION", DRIVER_VERSION)
    replace_line(extension_vars, "NVIDIA_PKGS_PRODUCTION_AMD64_SHA256", AMD64_SHA256)
    replace_line(extension_vars, "NVIDIA_PKGS_PRODUCTION_ARM64_SHA256", ARM64_SHA256)



def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pkgs", type=Path, required=True)
    parser.add_argument("--extensions", type=Path, required=True)
    parser.add_argument("--amd64-sha512")
    parser.add_argument("--arm64-sha512")
    args = parser.parse_args()
    if (args.amd64_sha512 is None) != (args.arm64_sha512 is None):
        parser.error("both --amd64-sha512 and --arm64-sha512 are required together")
    patch(args.pkgs, args.extensions, args.amd64_sha512, args.arm64_sha512)
    print(f"Patched Talos 1.15.0 NVIDIA proprietary driver sources to {DRIVER_VERSION}")


if __name__ == "__main__":
    main()
