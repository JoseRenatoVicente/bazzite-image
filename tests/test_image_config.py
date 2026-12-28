from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ImageConfigTest(unittest.TestCase):
    def test_compute_dependencies_are_not_removed(self):
        script = (ROOT / "build_files/build.sh").read_text()
        patterns = script.split("REMOVE_PATTERNS=(", 1)[1].split("\n)", 1)[0]
        removed = {line.strip() for line in patterns.splitlines()}
        for package in (
            "intel-compute-runtime",
            "intel-opencl",
            "intel-level-zero",
            "intel-opencl-clang",
            "intel-igc",
            "intel-igc-libs",
            "clang-libs",
            "spirv-llvm-translator",
        ):
            with self.subTest(package=package):
                self.assertNotIn(package, removed)

    def test_hibernation_does_not_change_lid_action_by_default(self):
        for base in ("usr/lib", "etc"):
            path = ROOT / "system_files" / base / "systemd/logind.conf.d"
            self.assertFalse(path.exists())

    def test_shipped_public_key_matches_the_signing_key(self):
        shipped = ROOT / "system_files/etc/pki/containers/bazzite-image.pub"
        self.assertEqual(shipped.read_bytes(), (ROOT / "cosign.pub").read_bytes())


if __name__ == "__main__":
    unittest.main()
