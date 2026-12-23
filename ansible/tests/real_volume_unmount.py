"""opw-volume-unmount --prove and opw-volume on real mounts (VOLUME-DELETE-ATTACHED): an ext4 filesystem on a loop device,
held in a mount namespace of its own as a container holds one. Run as root on a machine that is thrown away, in no
container: it mounts, and writes /etc/fstab, /srv and /run. CI does (Infra CI, "Volume scripts on real mounts"); the name
keeps it out of unittest's discovery.

    sudo python3 ansible/tests/real_volume_unmount.py

Only what no test disk can have is stood in for: where the system disk is, and that a loop device is a whole disk."""
import os
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

FILES = Path(__file__).resolve().parent.parent / "roles/volumes/files"
NAME = "opwtest"
LABEL = f"opw-{NAME}"
POINT = Path("/srv") / NAME
BELOW = Path("/run/opw-volume.below")
FSTAB = Path("/etc/fstab")
LINE = f"LABEL={LABEL} {POINT} ext4 defaults,nofail 0 2"


def sh(*argv, check=True, **kwargs):
    return subprocess.run([str(a) for a in argv], check=check, capture_output=True, text=True, **kwargs)


class RealUnmountTest(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.fstab = FSTAB.read_text() if FSTAB.exists() else ""
        self.addCleanup(self.clean_up)
        self.holder = None
        self.loops = []
        self.links = []
        self.system = self.loop("system")
        self.device = self.loop("data")
        # Where opw-volume looks for them: units 0 and 1 of one controller.
        by_path = Path("/dev/disk/by-path")
        by_path.mkdir(parents=True, exist_ok=True)
        for unit, device in enumerate((self.system, self.device)):
            link = by_path / f"pci-0000:opwtest-scsi-9:0:{unit}:0"
            link.symlink_to(device)
            self.links.append(link)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        self.stand_in("findmnt", f'if [ "$*" = "-no SOURCE /" ]; then echo {self.system}; exit 0; fi')
        self.stand_in("lsblk", 'if [ "$1 $2" = "-dno TYPE" ]; then echo disk; exit 0; fi')
        self.volume()
        self.assertTrue(self.mounted())
        (POINT / "kept.txt").write_text("kept")

    def stand_in(self, tool, first):
        real = sh("which", tool).stdout.strip()
        path = self.bin / tool
        path.write_text(f'#!/bin/sh\n{first}\nexec {real} "$@"\n')
        path.chmod(0o755)

    def loop(self, name):
        image = self.dir / name
        with open(image, "wb") as f:
            f.truncate(32 * 1024 * 1024)
        device = sh("losetup", "-f", "--show", image).stdout.strip()
        self.loops.append(device)
        return device

    def clean_up(self):
        self.release()
        sh("swapoff", POINT / "swap", check=False)
        for _ in range(3):
            sh("umount", POINT, check=False)
        sh("chattr", "-i", POINT, check=False)
        for link in self.links:
            link.unlink(missing_ok=True)
        for device in self.loops:
            sh("losetup", "-d", device, check=False)
        FSTAB.write_text(self.fstab)
        sh("rm", "-rf", POINT, self.dir)

    def env(self):
        return dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}")

    def volume(self):
        result = sh("/bin/sh", FILES / "opw-volume.sh", NAME, "1", check=False, env=self.env())
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def unmount(self, *options, folders=()):
        return sh("/bin/sh", FILES / "opw-volume-unmount.sh", *options, NAME, *folders, check=False, env=self.env())

    # As a container has it: a process in a mount namespace whose mounts don't follow the host's.
    def hold(self):
        self.holder = subprocess.Popen(["unshare", "--mount", "--propagation", "private", "sleep", "300"])
        for _ in range(100):
            if Path(f"/proc/{self.holder.pid}/comm").read_text().strip() == "sleep":
                return
            time.sleep(0.05)
        self.fail("the holder didn't start")

    def release(self):
        if self.holder:
            self.holder.send_signal(signal.SIGKILL)
            self.holder.wait()
            self.holder = None

    def mounted(self):
        return sh("findmnt", "-rn", POINT, check=False).returncode == 0

    def flag(self):
        return "i" in sh("lsattr", "-d", POINT).stdout.split()[0]

    def nothing_left_behind(self):
        self.assertNotIn(str(BELOW), sh("findmnt", "-rn", "-o", "TARGET").stdout, "the script left its own mount")

    def test_proves_nothing_has_it_then_opens_the_folder_when_it_is_mounted_again(self):
        result = self.unmount("--prove")
        self.assertEqual((result.returncode, result.stdout), (0, "changed\n"), result.stderr)
        self.assertFalse(self.mounted())
        self.assertNotIn(LABEL, FSTAB.read_text())
        self.assertTrue(self.flag())
        with self.assertRaises(PermissionError):  # root too: nothing reaches the system disk unseen
            (POINT / "stray").write_text("x")
        self.nothing_left_behind()
        again = self.unmount("--prove")
        self.assertEqual((again.returncode, again.stdout), (0, ""), again.stderr)

        self.volume()
        self.assertTrue(self.mounted())
        self.assertEqual((POINT / "kept.txt").read_text(), "kept")
        self.nothing_left_behind()
        self.assertEqual(self.volume().stdout, "")  # nothing left to change
        sh("umount", POINT)
        self.assertFalse(self.flag())

    def test_refuses_while_another_mount_namespace_has_it_and_names_who(self):
        self.hold()
        plain = sh("umount", POINT, check=False)
        self.assertEqual(plain.returncode, 0, "umount alone should succeed here: that is what the proof is for")
        sh("mount", POINT)
        self.release()
        self.hold()
        result = self.unmount("--prove")
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{POINT} was unmounted, but it is still mounted for sleep (process {self.holder.pid})", result.stderr)
        self.assertIn(LINE, FSTAB.read_text())
        self.nothing_left_behind()
        self.volume()  # as the worker then does
        self.assertTrue(self.mounted())
        self.release()
        self.assertEqual(self.unmount("--prove").returncode, 0)

    def test_stops_before_the_unmount_when_the_folder_underneath_holds_anything(self):
        sh("umount", POINT)
        (POINT / "stray").write_text("x")
        sh("mount", POINT)
        result = self.unmount("--prove")
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{POINT} on the system disk, under the volume, isn't empty", result.stderr)
        self.assertTrue(self.mounted())
        self.assertIn(LINE, FSTAB.read_text())
        self.nothing_left_behind()

    def test_names_who_has_a_file_open_and_leaves_it_mounted(self):
        with open(POINT / "kept.txt"):
            result = self.unmount("--prove")
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stderr, rf"couldn't unmount {POINT}: \S+ \(process {os.getpid()}\) still uses it")
        self.assertTrue(self.mounted())
        self.nothing_left_behind()

    def test_names_a_loop_device_and_a_swap_file_which_no_process_has_open(self):
        image = POINT / "disk.img"
        with open(image, "wb") as f:
            f.truncate(1024 * 1024)
        self.loops.append(sh("losetup", "-f", "--show", image).stdout.strip())
        self.assertIn(f"the loop device {self.loops[-1]} on {image} still uses it", self.unmount("--prove").stderr)
        sh("losetup", "-d", self.loops.pop())
        swap = POINT / "swap"
        swap.write_bytes(b"\0" * 4 * 1024 * 1024)
        swap.chmod(0o600)
        sh("mkswap", swap)
        if sh("swapon", swap, check=False).returncode != 0:
            self.skipTest("this machine takes no swap file")
        self.assertIn(f"the swap file {swap} still uses it", self.unmount("--prove").stderr)
        self.assertTrue(self.mounted())

    def test_refuses_one_unmounted_lazily_and_names_who_still_has_it(self):
        with open(POINT / "kept.txt"):
            sh("umount", "-l", POINT)
            self.assertFalse(self.mounted())
            result = self.unmount("--prove")
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stderr, rf"{POINT} was unmounted, but \S+ \(process {os.getpid()}\) still has files open on it")

    # As a unit with RequiresMountsFor=/srv/<name> does.
    def test_refuses_when_systemd_mounts_it_back_as_the_fstab_line_goes(self):
        self.stand_in("systemctl", f"mount -L {LABEL} {POINT}; exit 0")
        result = self.unmount("--prove")
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{LABEL} was unmounted, but it is mounted again at {POINT}", result.stderr)
        self.assertTrue(self.mounted())

    # However it ends while it looks at the folder underneath: this machine's mounts are as they were, the volume's too.
    def test_leaves_no_mount_of_its_own_when_it_is_stopped_or_killed_while_it_looks(self):
        self.stand_in("chattr", 'touch "$OPW_TEST_LOOKING"; sleep 2')
        looking = self.dir / "looking"
        for stop in (signal.SIGTERM, signal.SIGKILL):
            with self.subTest(stop.name):
                script = subprocess.Popen(["/bin/sh", str(FILES / "opw-volume-unmount.sh"), "--prove", NAME], env=dict(self.env(), OPW_TEST_LOOKING=str(looking)), stderr=subprocess.DEVNULL)
                for _ in range(200):
                    if looking.exists():
                        break
                    time.sleep(0.05)
                self.assertTrue(looking.exists(), "it never looked")
                self.nothing_left_behind()  # nor is it seen while it looks
                script.send_signal(stop)
                script.wait()
                self.nothing_left_behind()
                self.assertTrue(self.mounted())
                self.assertEqual((POINT / "kept.txt").read_text(), "kept")
                looking.unlink()
                time.sleep(2.5)  # its look ends by itself
        (self.bin / "chattr").unlink()
        self.assertEqual(self.unmount("--prove").returncode, 0)

    def test_checks_a_services_folder_again_only_while_it_is_mounted(self):
        self.assertEqual(self.unmount("--prove", folders=("postgresql",)).returncode, 0)
        self.assertIn("can't check its data", self.unmount("--prove", folders=("postgresql",)).stderr)
        self.assertEqual(self.unmount("--prove", "--again", folders=("postgresql",)).returncode, 0)
        self.volume()
        (POINT / "postgresql").mkdir()
        (POINT / "postgresql/PG_VERSION").write_text("17")
        self.assertIn("holds a service's data", self.unmount("--prove", "--again", folders=("postgresql",)).stderr)
        self.assertTrue(self.mounted())


if __name__ == "__main__":
    if os.geteuid() != 0:
        raise SystemExit("run as root, on a machine that is thrown away")
    unittest.main(verbosity=2)
