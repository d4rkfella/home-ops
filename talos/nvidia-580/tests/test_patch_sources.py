import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import patch_sources


class PatchSourcesTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.pkgs = root / "pkgs"
        self.extensions = root / "extensions"
        (self.pkgs / "nonfree/kmod-nvidia/production").mkdir(parents=True)
        (self.extensions / "nvidia-gpu/nvidia-container-toolkit/nvidia-pkgs/production").mkdir(parents=True)
        (self.extensions / "nvidia-gpu").mkdir(parents=True, exist_ok=True)

        (self.pkgs / "Pkgfile").write_text(
            "  nvidia_driver_production_version: 595.112.13\n"
            "  nvidia_driver_production_amd64_sha256: old-amd\n"
            "  nvidia_driver_production_arm64_sha256: old-arm\n"
            "  nvidia_driver_production_amd64_sha512: old-amd-512\n"
            "  nvidia_driver_production_arm64_sha512: old-arm-512\n"
        )
        (self.pkgs / "nonfree/kmod-nvidia/production/pkg.yaml").write_text(
            '        sha256: "{{ .nvidia_driver_production_amd64_sha256 }}"\n'
            '        sha512: "{{ .nvidia_driver_production_amd64_sha512 }}"\n'
            '        sha256: "{{ .nvidia_driver_production_arm64_sha256 }}"\n'
            '        sha512: "{{ .nvidia_driver_production_arm64_sha512 }}"\n'
        )
        (self.extensions / "nvidia-gpu/vars.yaml").write_text(
            "NVIDIA_DRIVER_PRODUCTION_VERSION: 595.112.13\n"
            "NVIDIA_PKGS_PRODUCTION_AMD64_SHA256: old-amd\n"
            "NVIDIA_PKGS_PRODUCTION_ARM64_SHA256: old-arm\n"
            "NVIDIA_PKGS_PRODUCTION_AMD64_SHA512: old-amd-512\n"
            "NVIDIA_PKGS_PRODUCTION_ARM64_SHA512: old-arm-512\n"
        )
        (self.extensions / "nvidia-gpu/nvidia-container-toolkit/nvidia-pkgs/production/pkg.yaml").write_text(
            "        sha256: {{ .NVIDIA_PKGS_PRODUCTION_AMD64_SHA256 }}\n"
            "        sha512: {{ .NVIDIA_PKGS_PRODUCTION_AMD64_SHA512 }}\n"
            "        sha256: {{ .NVIDIA_PKGS_PRODUCTION_ARM64_SHA256 }}\n"
            "        sha512: {{ .NVIDIA_PKGS_PRODUCTION_ARM64_SHA512 }}\n"
        )

    def tearDown(self):
        self.temp.cleanup()

    def test_patches_driver_version_and_archive_hashes(self):
        patch_sources.patch(self.pkgs, self.extensions)
        pkgfile = (self.pkgs / "Pkgfile").read_text()
        extension_vars = (self.extensions / "nvidia-gpu/vars.yaml").read_text()
        self.assertIn("nvidia_driver_production_version: 580.196.07", pkgfile)
        self.assertIn(patch_sources.AMD64_SHA256, pkgfile)
        self.assertIn(patch_sources.ARM64_SHA256, pkgfile)
        self.assertIn("NVIDIA_DRIVER_PRODUCTION_VERSION: 580.196.07", extension_vars)
        self.assertIn(patch_sources.AMD64_SHA256, extension_vars)
        self.assertIn(patch_sources.ARM64_SHA256, extension_vars)
        self.assertIn("NVIDIA_PKGS_PRODUCTION_AMD64_SHA512", extension_vars)

    def test_populates_required_sha512_pins_in_both_source_trees(self):
        amd64 = "a" * 128
        arm64 = "b" * 128
        patch_sources.patch(self.pkgs, self.extensions, amd64, arm64)
        pkgfile = (self.pkgs / "Pkgfile").read_text()
        extension_vars = (self.extensions / "nvidia-gpu/vars.yaml").read_text()
        self.assertIn(f"nvidia_driver_production_amd64_sha512: {amd64}", pkgfile)
        self.assertIn(f"nvidia_driver_production_arm64_sha512: {arm64}", pkgfile)
        self.assertIn(f"NVIDIA_PKGS_PRODUCTION_AMD64_SHA512: {amd64}", extension_vars)
        self.assertIn(f"NVIDIA_PKGS_PRODUCTION_ARM64_SHA512: {arm64}", extension_vars)

    def test_fails_closed_when_upstream_layout_changes(self):
        (self.pkgs / "Pkgfile").write_text("nvidia_driver_production_version: 595.112.13\n")
        with self.assertRaises(ValueError):
            patch_sources.patch(self.pkgs, self.extensions)


if __name__ == "__main__":
    unittest.main()
