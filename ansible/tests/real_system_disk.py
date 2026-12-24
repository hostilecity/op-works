"""opw-system-disk on real partitions (SYSTEM-DISK-GROW): a disk image on a loop device, laid out as Debian's installers and
the console's images do, made bigger, and grown while it is mounted. After each step the script is killed, with and without
the machine losing its power after it, and the next run has to finish. Run as root on a machine that is thrown away, in no
container; CI does (Infra CI, "Volume scripts on real mounts"). The name keeps it out of unittest's discovery.

    sudo python3 ansible/tests/real_system_disk.py

The system is mounted at /mnt/opwsys. What would change the machine itself is stood in for: systemctl and update-initramfs."""
import json
import os
import shutil
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "roles/system_disk/files/opw-system-disk.py"
ROOT = Path("/mnt/opwsys")
MIB = 1024 * 1024
SMALL, BIG = 300 * MIB, 700 * MIB
SWAP = 64  # MiB
VG = "opwsysvg"
SWAPFILE = ROOT / "swapfile-opw"
LINE = "/swapfile-opw none swap sw,nofail 0 0"

# Each as sfdisk takes it, in MiB, and which partition is what. Debian's installer on BIOS, with and without its own /boot
# and LVM; on UEFI; and the console's images, whose root is the first partition by number and the last on the disk.
DOS_SWAP = ("dos", f"start=1MiB, size=200MiB, type=83, bootable\nstart=202MiB, size={SWAP + 1}MiB, type=5\nstart=203MiB, size={SWAP}MiB, type=82\n", {"root": 1, "swap": 5})
GPT_SWAP = ("gpt", f"start=1MiB, size=32MiB, type=uefi\nstart=33MiB, size=180MiB, type=linux\nstart=213MiB, size={SWAP}MiB, type=swap\n", {"root": 2, "swap": 3})
GPT_LAST = ("gpt", "/dev/sda14 : start=1MiB, size=4MiB, type=21686148-6449-6E6F-744E-656564454649\n/dev/sda15 : start=5MiB, size=32MiB, type=uefi\n/dev/sda1 : start=37MiB, type=linux\n", {"root": 1})
DOS_LAST = ("dos", "start=1MiB, size=32MiB, type=83\nstart=33MiB, type=83\n", {"root": 2})
DOS_LOGICAL = ("dos", "start=1MiB, size=32MiB, type=83\nstart=33MiB, type=5\nstart=34MiB, type=83\n", {"root": 5})
LVM_LOGICAL = ("dos", "start=1MiB, size=32MiB, type=83\nstart=33MiB, type=5\nstart=34MiB, type=8e\n", {"pv": 5})
LVM_GPT = ("gpt", "start=1MiB, size=32MiB, type=uefi\nstart=33MiB, type=lvm\n", {"pv": 2})
SWAP_STEPS = ["journal", "fstab", "swapoff", "table", "kernel", "grow", "swapfile", "swapon", "resume", "initramfs"]


def sh(*argv, check=True, **kwargs):
    return subprocess.run([str(a) for a in argv], check=check, capture_output=True, text=True, **kwargs)


def lvm_works():
    return shutil.which("lvs") is not None and "device-mapper" in Path("/proc/devices").read_text()


class RealSystemDiskTest(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.image = self.dir / "disk"
        self.device = None
        self.lvm = False
        self.addCleanup(self.clean_up)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        self.stand_in("systemctl", "exit 0")
        self.stand_in("update-initramfs", f'echo "$*" >> {self.dir}/initramfs; [ ! -e {self.dir}/initramfs-fails ]')

    def stand_in(self, tool, body):
        (self.bin / tool).write_text(f"#!/bin/sh\n{body}\n")
        (self.bin / tool).chmod(0o755)

    def clean_up(self):
        self.stop()
        shutil.rmtree(self.dir)

    def part(self, number):
        return f"{self.device}p{number}"

    def lay_out(self, layout, fs="ext4"):
        self.stop()  # one that failed before may have left its own
        (self.dir / "initramfs").unlink(missing_ok=True)
        self.fs = fs
        label, lines, self.numbers = layout
        with open(self.image, "wb") as f:
            f.truncate(SMALL * (2 if fs == "xfs" else 1))  # XFS takes no less than 300 MB
        table = "\n".join(lines.splitlines()).replace("/dev/sda", f"{self.image}")
        sh("sfdisk", self.image, input=f"label: {label}\n{table}\n")
        self.attach()
        self.lvm = "pv" in self.numbers
        if self.lvm:
            sh("vgcreate", "-y", VG, self.part(self.numbers["pv"]))
            sh("lvcreate", "-y", "-L", "150M", "-n", "root", VG)
            sh("lvcreate", "-y", "-L", "16M", "-n", "swap_1", VG)
            sh("lvcreate", "-y", "-l", "100%FREE", "-n", "spare", VG)
            sh("lvreduce", "-y", "-f", "-L", "-20M", f"{VG}/spare")  # free space of the owner's
        root = self.root_device()
        sh(f"mkfs.{fs}", "-f" if fs == "xfs" else "-F", root)
        ROOT.mkdir(exist_ok=True)
        sh("mount", root, ROOT)
        (ROOT / "etc/initramfs-tools/conf.d").mkdir(parents=True)
        lines = ["# made by the installer", f"UUID={self.uuid(root)} / {fs} errors=remount-ro 0 1"]
        if "swap" in self.numbers:
            swap = self.part(self.numbers["swap"])
            sh("mkswap", swap)
            sh("swapon", swap)
            lines.append(f"UUID={self.uuid(swap)} none swap sw 0 0")
            (ROOT / "etc/initramfs-tools/conf.d/resume").write_text(f"RESUME=UUID={self.uuid(swap)}\n")
        self.fstab = "\n".join(lines) + "\n"
        (ROOT / "etc/fstab").write_text(self.fstab)
        (ROOT / "kept").write_bytes(os.urandom(5 * MIB))
        self.kept = (ROOT / "kept").read_bytes()
        sh("sync")

    def uuid(self, device):
        return sh("blkid", "-p", "-o", "value", "-s", "UUID", device).stdout.strip()

    def root_device(self):
        return f"/dev/{VG}/root" if self.lvm else self.part(self.numbers["root"])

    def attach(self):
        self.device = sh("losetup", "-P", "-f", "--show", self.image).stdout.strip()
        if shutil.which("udevadm"):
            sh("udevadm", "settle", check=False)
        time.sleep(0.2)
        if not list(Path("/sys/class/block").glob(Path(self.device).name + "p*")):  # a kernel that can't read tables itself
            sh("partx", "--add", self.device)

    def bigger(self):
        with open(self.image, "r+b") as f:
            f.truncate(self.image.stat().st_size + BIG - SMALL)
        sh("losetup", "-c", self.device)

    def stop(self):
        """The machine goes off: nothing is left but what is on the disk."""
        for swap in self.swaps():
            sh("swapoff", swap, check=False)
        sh("umount", ROOT, check=False)
        if self.device:
            if self.lvm:
                sh("vgchange", "-an", VG, check=False)
            sh("losetup", "-d", self.device, check=False)
            self.device = None

    def restart(self):
        self.stop()
        self.attach()
        if self.lvm:
            sh("pvscan", "--cache", check=False)
            sh("vgchange", "-ay", VG)
        root = self.root_device()
        if self.fs == "ext4":
            checked = sh("fsck.ext4", "-p", root, check=False)  # as a boot does: it plays the journal and finds nothing wrong
            self.assertLessEqual(checked.returncode, 1, checked.stdout)
        sh("mount", root, ROOT)
        # Every line a boot waits for has its device. Only the swap file may be missing, which it goes on without.
        for line in (ROOT / "etc/fstab").read_text().splitlines():
            if line.startswith("UUID="):
                self.assertTrue(sh("blkid", "-U", line.split()[0][5:], check=False).stdout or self.known(line), line)
            elif not line.startswith("#"):
                self.assertEqual(line, LINE)

    def known(self, line):
        uuid = line.split()[0][5:]
        return any(self.uuid_or_none(p) == uuid for p in [self.root_device(), *Path("/dev").glob(Path(self.device).name + "p*")])

    def uuid_or_none(self, device):
        return sh("blkid", "-p", "-o", "value", "-s", "UUID", device, check=False).stdout.strip()

    def swaps(self):
        own = [str(ROOT)] + ([self.device] if self.device else [])
        return [line.split()[0] for line in Path("/proc/swaps").read_text().splitlines()[1:] if line.startswith(tuple(own))]

    def script(self, *args, die=None):
        env = {**os.environ, "OPW_SYSTEM_ROOT": str(ROOT), "PATH": f"{self.bin}:{os.environ['PATH']}", **({"OPW_SYSTEM_DIE": die} if die else {})}
        return sh("python3", SCRIPT, *args, check=False, env=env)

    def read(self):
        done = self.script("--read")
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    def grown(self, done, at_least):
        self.assertEqual((done.returncode, done.stdout), (0, "changed\n"), done.stderr)
        self.whole(at_least)
        table = sh("sfdisk", "--dump", self.device).stdout
        again = self.script()
        self.assertEqual((again.returncode, again.stdout), (0, ""), again.stderr)  # nothing left to do, so nothing is done
        self.assertEqual(sh("sfdisk", "--dump", self.device).stdout, table)
        self.assertEqual((self.read()["unused"], self.read()["why"]), (0, None))

    def whole(self, at_least):
        size = os.statvfs(ROOT)
        self.assertGreater(size.f_blocks * size.f_frsize, at_least * MIB * 0.9)
        self.assertEqual((ROOT / "kept").read_bytes(), self.kept)
        self.assertFalse((ROOT / "var/lib/opw/system-disk.json").exists())

    def swap_moved(self):
        self.assertEqual(self.swaps(), [str(SWAPFILE)])
        self.assertEqual((SWAPFILE.stat().st_size, SWAPFILE.stat().st_mode & 0o777), (SWAP * MIB, 0o600))
        self.assertEqual((ROOT / "etc/fstab").read_text(), "\n".join(self.fstab.splitlines()[:-1] + [LINE]) + "\n")
        self.assertEqual((ROOT / "etc/initramfs-tools/conf.d/resume").read_text(), "RESUME=none\n")
        self.assertIn("-u -k all", (self.dir / "initramfs").read_text())
        self.assertFalse(Path(self.part(self.numbers["swap"])).exists())
        self.assertFalse(list(ROOT.glob("**/*.opw-new")))

    def killed(self, step):
        done = self.script(die=step)
        self.assertEqual(done.returncode, -signal.SIGKILL, f"{step}: {done.stdout}{done.stderr}")

    def test_root_last(self):
        for layout in (GPT_LAST, DOS_LAST, DOS_LOGICAL):
            for fs in ("ext4", "xfs"):
                with self.subTest(layout=layout[1], fs=fs):
                    if fs == "xfs" and sh("which", "mkfs.xfs", check=False).returncode:
                        continue
                    self.lay_out(layout, fs)
                    self.assertEqual(self.script().stdout, "")  # nothing to grow yet
                    self.bigger()
                    self.assertEqual({k: v for k, v in self.read().items() if k != "disk"} | {"unused": self.read()["unused"] > 350 * MIB}, {"layout": "last", "unused": True, "why": None})
                    self.grown(self.script(), 600)
                    self.restart()
                    self.whole(600)
                    self.stop()

    def test_root_last_killed_after_each_step(self):
        for layout, steps in ((GPT_LAST, ["table", "kernel", "grow"]), (DOS_LOGICAL, ["extended", "table", "kernel", "grow"])):
            self.each_step(layout, steps, lambda: None)

    def test_swap_behind_root(self):
        for layout in (DOS_SWAP, GPT_SWAP):
            with self.subTest(layout=layout[1]):
                self.lay_out(layout)
                self.assertEqual((self.script().stdout, self.swaps()), ("", [self.part(self.numbers["swap"])]))  # swap stays while there is nothing to gain
                self.bigger()
                self.assertEqual((self.read()["layout"], self.read()["why"]), ("swap", None))
                self.grown(self.script(), 600)
                self.swap_moved()
                self.restart()
                self.whole(600)
                self.stop()

    def test_swap_behind_root_killed_after_each_step(self):
        for layout in (DOS_SWAP, GPT_SWAP):
            self.each_step(layout, SWAP_STEPS, self.swap_moved)

    def each_step(self, layout, steps, then):
        for step in steps:
            for power in (True, False):
                with self.subTest(layout=layout[1], step=step, power=power):
                    self.lay_out(layout)
                    self.bigger()
                    self.killed(step)
                    self.assertGreaterEqual(self.read()["unused"], 0)
                    if not power:
                        self.restart()
                        self.assertEqual((ROOT / "kept").read_bytes(), self.kept)
                    done = self.script()
                    self.assertEqual(done.returncode, 0, done.stderr)
                    self.whole(600)
                    then()
                    self.restart()
                    self.whole(600)
                    self.stop()

    def test_puts_the_swap_back_when_the_table_cant_be_written(self):
        self.lay_out(DOS_SWAP)
        self.bigger()
        table = sh("sfdisk", "--dump", self.device).stdout
        real = shutil.which("sfdisk")
        self.stand_in("sfdisk", f'case "$*" in *--no-act*) echo "no" >&2; exit 1 ;; esac; exec {real} "$@"')
        done = self.script()
        self.assertEqual((done.returncode, done.stderr), (1, "opw-system-disk: sfdisk failed: no\n"))
        self.assertEqual((self.swaps(), (ROOT / "etc/fstab").read_text(), sh("sfdisk", "--dump", self.device).stdout), ([self.part(5)], self.fstab, table))
        (self.bin / "sfdisk").unlink()
        self.grown(self.script(), 600)

    def test_finishes_when_the_boot_files_couldnt_be_made(self):
        self.lay_out(DOS_SWAP)
        self.bigger()
        (self.dir / "initramfs-fails").touch()
        self.assertEqual(self.script().returncode, 1)
        self.assertGreater(self.read()["unused"], 0)  # there is something left to finish
        (self.dir / "initramfs-fails").unlink()
        self.assertEqual(self.script().returncode, 0)
        self.swap_moved()

    def test_refuses_before_it_touches_anything(self):
        def refused(words):
            self.bigger()
            before = [sh("sfdisk", "--dump", self.device).stdout, (ROOT / "etc/fstab").read_text(), self.swaps()]
            self.assertEqual(self.read()["why"], words)
            done = self.script()
            self.assertEqual((done.returncode, done.stderr), (1, f"opw-system-disk: {words}\n"))
            self.assertEqual([sh("sfdisk", "--dump", self.device).stdout, (ROOT / "etc/fstab").read_text(), self.swaps()], before)
            self.assertFalse((ROOT / "var/lib/opw").exists())

        self.lay_out(("dos", "start=1MiB, size=200MiB, type=83\nstart=202MiB, size=64MiB, type=83\n", {"root": 1}))
        sh("mkfs.ext4", "-F", self.part(2))
        refused(f"partition {Path(self.part(2)).name} is in the way")
        self.stop()
        self.lay_out(DOS_SWAP)
        (ROOT / "etc/default").mkdir()
        (ROOT / "etc/default/grub").write_text('# resume=\nGRUB_CMDLINE_LINUX="resume=UUID=x"\n')
        refused("swap is in the way, and is set up for hibernation")
        (ROOT / "etc/default/grub").unlink()
        (ROOT / "etc/crypttab").write_text(f"swap UUID={self.uuid(self.part(5))} /dev/urandom swap\n")
        refused("swap is in the way, and is encrypted")
        (ROOT / "etc/crypttab").unlink()
        SWAPFILE.touch()
        refused("there is a /swapfile-opw already")

    @unittest.skipUnless(os.environ.get("OPW_NEED_LVM") or lvm_works(), "no device-mapper in this kernel")
    def test_lvm(self):
        for layout in (LVM_LOGICAL, LVM_GPT):
            with self.subTest(layout=layout[1]):
                self.lay_out(layout)
                free = self.free()
                self.assertGreater(free, 0)
                self.bigger()
                self.assertEqual((self.read()["layout"], self.read()["why"]), ("lvm", None))
                self.grown(self.script(), 500)
                self.assertEqual(self.free(), free)  # the owner's own free space stays free
                self.restart()
                self.whole(500)
                self.stop()

    @unittest.skipUnless(os.environ.get("OPW_NEED_LVM") or lvm_works(), "no device-mapper in this kernel")
    def test_lvm_killed_after_each_step(self):
        for step in ["journal", "extended", "table", "kernel", "pvresize", "lvextend", "grow"]:
            for power in (True, False):
                with self.subTest(step=step, power=power):
                    self.lay_out(LVM_LOGICAL)
                    free = self.free()
                    self.bigger()
                    self.killed(step)
                    if not power:
                        self.restart()
                    self.assertEqual(self.script().returncode, 0)
                    self.whole(500)
                    self.assertEqual(self.free(), free)
                    self.stop()

    def free(self):
        return int(sh("vgs", "--noheadings", "-o", "vg_free_count", VG).stdout)


if __name__ == "__main__":
    unittest.main()
