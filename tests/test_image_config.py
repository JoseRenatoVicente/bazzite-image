import os
from pathlib import Path
import subprocess
import tempfile
import tomllib
import unittest
from xml.etree import ElementTree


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

    def test_touchpad_scrolls_like_windows_by_default(self):
        script = (ROOT / "build_files/build.sh").read_text()
        block = script.split("cat >>/etc/xdg/kcminputrc <<'EOF'\n", 1)[1]
        lines = block.split("\nEOF\n", 1)[0].split()
        self.assertEqual(lines, ["[Libinput][Defaults][Touchpad]", "NaturalScroll=true"])

    def test_shipped_public_key_matches_the_signing_key(self):
        shipped = ROOT / "system_files/etc/pki/containers/bazzite-image.pub"
        self.assertEqual(shipped.read_bytes(), (ROOT / "cosign.pub").read_bytes())

    def test_firewall_zone_opens_nothing(self):
        path = ROOT / "system_files/usr/lib/firewalld/zones/closed.xml"
        zone = ElementTree.parse(path).getroot()
        self.assertLessEqual({child.tag for child in zone}, {"short", "description"})
        self.assertNotIn("target", zone.attrib)

    def test_time_sources_are_all_authenticated(self):
        lines = (ROOT / "system_files/etc/chrony.conf").read_text().splitlines()
        sources = [l for l in lines if l.startswith(("server ", "pool ", "sourcedir"))]
        self.assertTrue(sources)
        for source in sources:
            self.assertIn("nts", source.split())

    def test_kernel_arguments_are_valid(self):
        for path in (ROOT / "system_files/usr/lib/bootc/kargs.d").glob("*.toml"):
            config = tomllib.loads(path.read_text())
            self.assertLessEqual(set(config), {"kargs", "match-architectures"})
            self.assertTrue(all(" " not in karg for karg in config["kargs"]))

    def test_shutdown_timeout_overrides_the_base(self):
        # systemd applies drop-ins by file name; Bazzite uses timeout.conf
        for manager in ("system", "user"):
            path = ROOT / f"system_files/usr/lib/systemd/{manager}.conf.d"
            files = [f for f in path.iterdir() if "TimeoutStopSec" in f.read_text()]
            self.assertEqual(len(files), 1)
            self.assertGreater(files[0].name, "timeout.conf")


class LocalToolsTest(unittest.TestCase):
    def test_recipes_call_executable_scripts(self):
        recipes = (ROOT / "system_files/usr/share/ublue-os/just/60-custom.just").read_text()
        for name in ("disk-lock", "hibernation", "ssh-tpm-key"):
            path = f"usr/libexec/bazzite-image/{name}"
            self.assertIn(f"/{path} ", recipes)
            self.assertTrue(os.access(ROOT / "system_files" / path, os.X_OK))

    def test_ssh_defaults_do_not_depend_on_the_environment(self):
        # ssh refuses to run when the configuration uses an unset variable
        path = ROOT / "system_files/etc/ssh/ssh_config.d/20-bazzite-image.conf"
        self.assertNotIn("${", path.read_text())


class InstallerEncryptionTest(unittest.TestCase):
    def setUp(self):
        self.kickstart = (ROOT / "installer/interactive-defaults.ks").read_text()
        section = self.kickstart.split("%pre-install", 1)[1].split("\n%end", 1)[0]
        self.script = section.split("\n", 1)[1]

    def test_autopart_is_encrypted_without_a_stored_passphrase(self):
        lines = self.kickstart.splitlines()
        autopart = [line for line in lines if line.startswith("autopart")]
        self.assertEqual(len(autopart), 1)
        self.assertIn("--encrypted", autopart[0])
        self.assertNotIn("--passphrase", self.kickstart)
        self.assertFalse(any(line.startswith("clearpart") for line in lines))

    def test_installer_keeps_the_firewall_of_the_image(self):
        self.assertIn("firewall --use-system-defaults", self.kickstart.splitlines())

    def run_check(self, mounts, swaps="/dev/zram0"):
        # Mocked devices are encrypted when their name contains "luks".
        with tempfile.TemporaryDirectory() as temp:
            for name, body in {
                "findmnt": f"printf '%s\\n' '{mounts}'",
                "swapon": f"printf '%s\\n' '{swaps}'",
                "lsblk": """
                    disk=sda
                    [[ "$3" != *nvme* ]] || disk=nvme0n1
                    if [[ "$2" == NAME,TYPE ]]; then echo "$disk disk"; exit; fi
                    case "$3" in *luks*) echo crypt ;; esac; echo part; echo disk""",
            }.items():
                path = Path(temp) / name
                path.write_text(f"#!/bin/bash\n{body}\n")
                path.chmod(0o755)
            env = {"PATH": temp + os.pathsep + os.environ["PATH"]}
            return subprocess.run(
                ["bash", "-c", self.script], env=env, capture_output=True
            ).returncode

    BOOT = "\n/mnt/sysimage/boot /dev/sda2\n/mnt/sysimage/boot/efi /dev/sda1"

    def test_encrypted_layout_is_accepted(self):
        mounts = "/mnt/sysimage /dev/mapper/luks-1\n/mnt/sysimage/proc proc"
        self.assertEqual(self.run_check(mounts + self.BOOT), 0)
        linked = (mounts + self.BOOT).replace("/mnt/", "/var/mnt/")
        self.assertEqual(self.run_check(linked), 0)

    def test_boot_partitions_must_be_on_the_system_disk(self):
        root = "/mnt/sysimage /dev/mapper/luks-1"
        for mount in ("boot", "boot/efi"):
            with self.subTest(mount):
                other = f"\n/mnt/sysimage/{mount} /dev/nvme0n1p1"
                self.assertNotEqual(self.run_check(root + other), 0)

    def test_unencrypted_layouts_are_refused(self):
        root = "/mnt/sysimage /dev/mapper/luks-1"
        for name, mounts, swaps in (
            ("root", "/mnt/sysimage /dev/sda3" + self.BOOT, ""),
            ("linked root", "/var/mnt/sysimage /dev/sda3", ""),
            ("home", root + "\n/mnt/sysimage/home /dev/sda4", ""),
            ("swap", root, "/dev/sda5"),
            ("no root found", "/mnt/sysimage/proc proc", ""),
        ):
            with self.subTest(name):
                self.assertNotEqual(self.run_check(mounts, swaps), 0)


if __name__ == "__main__":
    unittest.main()
