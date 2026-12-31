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

    def test_removes_only_optional_nvidia_sha512_pins(self):
        patch_sources.patch(self.pkgs, self.extensions)
        for path in (
            self.pkgs / "nonfree/kmod-nvidia/production/pkg.yaml",
            self.extensions / "nvidia-gpu/nvidia-container-toolkit/nvidia-pkgs/production/pkg.yaml",
        ):
            content = path.read_text()
            self.assertEqual(content.count("sha512:"), 2)
            self.assertEqual(content.count("sha256:"), 2)

    def test_fails_closed_when_upstream_layout_changes(self):
        (self.pkgs / "Pkgfile").write_text("nvidia_driver_production_version: 595.112.13\n")
        with self.assertRaises(ValueError):
            patch_sources.patch(self.pkgs, self.extensions)


if __name__ == "__main__":
    unittest.main()
