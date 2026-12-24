"""opw-system-disk on real partitions (SYSTEM-DISK-GROW): a disk image on a loop device, laid out as Debian's installers and
the console's images do, made bigger, and grown while it is mounted. After each step the script is killed, with and without
the machine losing its power after it, and the next run has to finish. Run as root on a machine that is thrown away, in no
container; CI does (Infra CI, "Volume scripts on real mounts"). The name keeps it out of unittest's discovery.

    sudo python3 ansible/tests/real_system_disk.py

The system is mounted at /mnt/opwsys. What would change the machine itself is stood in for: systemctl and update-initramfs."""
import fcntl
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
LVM_WHOLE = (None, "", {"pv": None})  # no partition table at all
LVM_GPT = ("gpt", "start=1MiB, size=32MiB, type=uefi\nstart=33MiB, type=lvm\n", {"pv": 2})
# fleet's own (2026-12-23), to the sector: Debian's installer on 16 GB, then grown to 40 GB, its swap an odd size, its
# extended partition two sectors before it.
FLEET = ("dos", "start=2048, size=31717376, type=83, bootable\nstart=31721470, size=1830914, type=f\nstart=31721472, size=1830912, type=82\n", {"root": 1, "swap": 5}, (16 * 1024 * MIB, 40 * 1024 * MIB))
FLEET_GB = 39 * 1024
# With room for the swap file, as on fleet, and without.
FILE_FIRST_STEPS = ["journal", "swapfile", "swapon", "fstab", "swapoff", "resume", "initramfs", "table", "kernel", "grow"]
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
        # Each boot file has what the last update wrote, and each update says whether apt could have been at work meanwhile.
        self.stand_in("lsinitramfs", 'grep -q "^good" "$1" || { echo "cpio: premature end of archive" >&2; exit 2; }; printf ".\\nbin\\ninit\\n"')
        (self.dir / "busy.py").write_text(f"import fcntl\nfor name in ('lock-frontend', 'lock'):\n    f = open('{ROOT}/var/lib/dpkg/' + name, 'a')\n    try:\n        fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)\n        print('free')\n    except OSError:\n        print('held')\n")
        self.stand_in("update-initramfs", f'echo "$*" >> {self.dir}/initramfs; cp {ROOT}/etc/initramfs-tools/conf.d/resume {self.dir}/booted 2>/dev/null; python3 {self.dir}/busy.py >> {self.dir}/locks; [ ! -e {self.dir}/initramfs-fails ] || exit 1; '
                      f'for f in {ROOT}/boot/initrd.img-*; do if [ -e {self.dir}/initramfs-breaks ]; then echo half > $f; else echo good > $f; fi; done; rm -f {self.dir}/initramfs-breaks')

    def stand_in(self, tool, body):
        (self.bin / tool).write_text(f"#!/bin/sh\n{body}\n")
        (self.bin / tool).chmod(0o755)

    def clean_up(self):
        self.stop()
        shutil.rmtree(self.dir)

    def part(self, number):
        return f"{self.device}p{number}" if number else self.device

    def lay_out(self, layout, fs="ext4"):
        self.stop()  # one that failed before may have left its own
        for had in ("initramfs", "locks", "booted"):
            (self.dir / had).unlink(missing_ok=True)
        self.fs, self.layout = fs, layout
        label, lines, self.numbers = layout[:3]
        self.small, self.big = layout[3] if len(layout) == 4 else (SMALL * (2 if fs == "xfs" else 1), BIG + (SMALL if fs == "xfs" else 0))  # XFS takes no less than 300 MB
        with open(self.image, "wb") as f:
            f.truncate(self.small)
        table = "\n".join(lines.splitlines()).replace("/dev/sda", f"{self.image}")
        if label:
            sh("sfdisk", self.image, input=f"label: {label}\n{table}\n")
        self.code = None
        if label == "dos":  # GRUB's, in the first sector and between it and the first partition
            self.code = [(0, os.urandom(440)), (512, os.urandom(MIB - 512))]
            with open(self.image, "r+b") as f:
                for at, code in self.code:
                    f.seek(at)
                    f.write(code)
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
        (ROOT / "boot").mkdir()
        for kernel in ("6.12.1", "6.12.9"):
            (ROOT / f"boot/initrd.img-{kernel}").write_text("good\n")
        lines = ["# made by the installer", f"UUID={self.uuid(root)} / {fs} errors=remount-ro 0 1"]
        if "swap" in self.numbers:
            swap = self.part(self.numbers["swap"])
            sh("mkswap", swap)
            sh("swapon", swap)
            lines.append(f"UUID={self.uuid(swap)} none swap sw 0 0")
            self.resume = f"RESUME=UUID={self.uuid(swap)}\n"
            (ROOT / "etc/initramfs-tools/conf.d/resume").write_text(self.resume)
            (self.dir / "booted").write_text(self.resume)
            self.swap_size = int(sh("blockdev", "--getsize64", swap).stdout)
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
        if self.layout[0] and not list(Path("/sys/class/block").glob(Path(self.device).name + "p*")):  # a kernel that can't read tables itself
            sh("partx", "--add", self.device)

    def bigger(self):
        with open(self.image, "r+b") as f:
            f.truncate(max(self.big, self.image.stat().st_size + 8 * MIB))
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
        """Its disk has another name than before, as sda may be sdb after a real one."""
        self.stop()
        taken = sh("losetup", "-f", "--show", self.bin / "systemctl").stdout.strip()
        self.attach()
        sh("losetup", "-d", taken)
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

        if self.code:  # it still finds its boot loader, and the partition that is to be started
            with open(self.device, "rb") as f:
                for at, code in self.code:
                    f.seek(at)
                    self.assertEqual(f.read(len(code)), code)
            self.assertEqual("bootable" in sh("sfdisk", "--dump", self.device).stdout, "bootable" in self.layout[1])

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
        table = sh("sfdisk", "--dump", self.device, check=False).stdout
        again = self.script()
        self.assertEqual((again.returncode, again.stdout), (0, ""), again.stderr)  # nothing left to do, so nothing is done
        self.assertEqual(sh("sfdisk", "--dump", self.device, check=False).stdout, table)
        self.assertEqual((self.read()["unused"], self.read()["why"]), (0, None))

    def whole(self, at_least):
        size = os.statvfs(ROOT)
        self.assertGreater(size.f_blocks * size.f_frsize, at_least * MIB * 0.9)
        self.assertEqual((ROOT / "kept").read_bytes(), self.kept)
        self.assertFalse((ROOT / "var/lib/opw/system-disk.json").exists())

    def swap_moved(self):
        self.assertEqual(self.swaps(), [str(SWAPFILE)])
        self.assertEqual((SWAPFILE.stat().st_size, SWAPFILE.stat().st_mode & 0o777), (self.swap_size, 0o600))
        self.assertEqual((ROOT / "etc/fstab").read_text(), "\n".join(self.fstab.splitlines()[:-1] + [LINE]) + "\n")
        self.assertEqual((ROOT / "etc/initramfs-tools/conf.d/resume").read_text(), "RESUME=none\n")
        self.assertIn("-u -k all", (self.dir / "initramfs").read_text())
        self.assertFalse(Path(self.part(self.numbers["swap"])).exists())
        self.assertFalse(list(ROOT.glob("**/*.opw-new")))
        self.assertEqual(set((self.dir / "locks").read_text().split()), {"held"})  # apt couldn't be writing the same files
        self.assertEqual({f.read_text() for f in (ROOT / "boot").iterdir()}, {"good\n"})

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

    def test_fleet(self):
        self.lay_out(FLEET)
        before = sh("sfdisk", "--dump", self.device).stdout
        self.bigger()
        self.assertEqual((self.read()["layout"], self.read()["why"]), ("swap", None))
        self.assertGreater(self.read()["unused"], 23 * 1024 * MIB)
        self.assertEqual(self.script("--table").stdout.strip(), before.strip())
        self.grown(self.script(), FLEET_GB)
        self.swap_moved()
        self.assertEqual((ROOT / "var/lib/opw/system-disk.table").read_text().strip(), before.strip())
        only = json.loads(sh("sfdisk", "--json", self.device).stdout)["partitiontable"]["partitions"]
        self.assertEqual([(p["start"], p["start"] + p["size"], p["type"], p["bootable"]) for p in only], [(2048, FLEET[3][1] // 512, "83", True)])
        self.restart()
        self.whole(FLEET_GB)

    def test_fleet_killed_after_each_step(self):
        def as_it_is():
            self.assertTrue(self.swaps())  # never without

        def as_it_starts():
            booted = (self.dir / "booted").read_text()  # what the boot files wait for is there
            self.assertTrue(booted == "RESUME=none\n" or self.known(booted.strip().removeprefix("RESUME=") + " "), booted)
            self.assertTrue(LINE not in (ROOT / "etc/fstab").read_text() or SWAPFILE.exists())

        self.each_step(FLEET, FILE_FIRST_STEPS, self.swap_moved, FLEET_GB, as_it_is, as_it_starts)

    def test_fleet_with_no_room_for_a_swap_file(self):
        self.lay_out(FLEET)
        free = os.statvfs(ROOT)
        full = ROOT / "full"
        with open(full, "wb") as f:
            os.posix_fallocate(f.fileno(), 0, free.f_bavail * free.f_frsize - 900 * MIB)
        self.bigger()
        self.grown(self.script(), FLEET_GB)
        self.swap_moved()

    def test_fleet_is_as_it_was_when_anything_before_the_table_fails(self):
        self.lay_out(FLEET)
        self.bigger()
        table = sh("sfdisk", "--dump", self.device).stdout
        real = shutil.which("sfdisk")

        def fails(words):
            done = self.script()
            self.assertEqual((done.returncode, words in done.stderr), (1, True), done.stderr)
            self.assertEqual((self.swaps(), (ROOT / "etc/fstab").read_text(), sh(real, "--dump", self.device).stdout), ([self.part(5)], self.fstab, table))
            self.assertEqual((ROOT / "etc/initramfs-tools/conf.d/resume").read_text(), self.resume)
            self.assertFalse(SWAPFILE.exists() or (ROOT / "var/lib/opw/system-disk.json").exists())

        (self.dir / "initramfs-fails").touch()
        fails("update-initramfs failed")
        (self.dir / "initramfs-fails").unlink()
        self.stand_in("sfdisk", f'case "$*" in *--no-act*) echo "no" >&2; exit 1 ;; esac; exec {real} "$@"')
        fails("sfdisk failed: no")
        self.assertEqual((self.dir / "booted").read_text(), self.resume)
        (self.bin / "sfdisk").unlink()
        (self.dir / "initramfs-breaks").touch()
        fails("the boot file initrd.img-6.12.1 can't be read after update-initramfs")
        self.assertEqual({f.read_text() for f in (ROOT / "boot").iterdir()}, {"good\n"})
        self.grown(self.script(), FLEET_GB)

    def untouched(self, table):
        self.assertEqual((self.swaps(), (ROOT / "etc/fstab").read_text(), sh("sfdisk", "--dump", self.device).stdout), ([self.part(5)], self.fstab, table))
        self.assertFalse(SWAPFILE.exists() or (ROOT / "var/lib/opw").exists() or (self.dir / "initramfs").exists())

    def test_leaves_swap_alone_when_nobody_was_told(self):
        self.lay_out(FLEET)
        self.bigger()
        table = sh("sfdisk", "--dump", self.device).stdout
        done = self.script("--keep-swap")
        self.assertEqual((done.returncode, done.stderr), (1, "opw-system-disk: swap is in the way, and nobody was told that it moves: start it again with Grow filesystem on its Disks tab\n"))
        self.untouched(table)
        self.killed("journal")  # one that was told, and stopped: whoever comes next finishes it
        self.grown(self.script("--keep-swap"), FLEET_GB)
        self.swap_moved()
        self.stop()
        self.lay_out(GPT_LAST)  # with no swap in the way it changes nothing
        self.bigger()
        self.grown(self.script("--keep-swap"), 600)

    def test_stops_with_nothing_done_beside_a_boot_file_it_cant_read(self):
        self.lay_out(FLEET)
        self.bigger()
        table = sh("sfdisk", "--dump", self.device).stdout
        stray = ROOT / "boot/initrd.img-old.new"
        stray.write_text("half\n")
        (ROOT / "var/lib/dpkg").mkdir(parents=True)
        self.stand_in("lsinitramfs", f'case "$1" in *old.new) python3 {self.dir}/busy.py >> {self.dir}/reading; esac; grep -q "^good" "$1" || exit 2; printf "init\\n"')
        words = "swap is in the way, and the boot file initrd.img-old.new can't be read: remove it if it is a leftover, or make it again"
        self.assertEqual(self.read()["why"], words)
        done = self.script()
        self.assertEqual((done.returncode, done.stderr), (1, f"opw-system-disk: {words}\n"))
        self.untouched(table)
        name = "lock-frontend"
        self.assertEqual((self.dir / "reading").read_text().split(), ["free", "free", "held", "held", "held", "held"])  # a read looks, then with the locks; a run only with them
        with open(ROOT / "var/lib/dpkg" / name, "a") as lock:  # apt may be writing it right now: a read doesn't say so
            fcntl.lockf(lock, fcntl.LOCK_EX)
            self.assertIsNone(self.read()["why"])
        stray.unlink()
        self.grown(self.script(), FLEET_GB)

    def test_a_read_lets_go_of_apts_locks(self):
        self.lay_out(FLEET)
        (ROOT / "boot/initrd.img-old.new").write_text("half\n")
        look = (f"import importlib.util, subprocess; spec = importlib.util.spec_from_file_location('s', '{SCRIPT}'); s = importlib.util.module_from_spec(spec); spec.loader.exec_module(s); "
                f"print(s.boot_file_refusal_now() is not None, len(s.HELD)); print(subprocess.run(['python3', '{self.dir}/busy.py'], capture_output=True, text=True).stdout)")
        env = {**os.environ, "OPW_SYSTEM_ROOT": str(ROOT), "PATH": f"{self.bin}:{os.environ['PATH']}"}
        self.assertEqual(sh("python3", "-c", look, env=env).stdout.split(), ["True", "0", "free", "free"])  # while it still runs

    def test_the_next_run_waits_for_boot_files_a_killed_one_left_being_made(self):
        self.lay_out(FLEET)
        self.bigger()
        made = (self.bin / "update-initramfs").read_text()
        started, ended = self.dir / "started", self.dir / "ended"
        self.stand_in("update-initramfs", f"touch {started}; sleep 3; touch {ended}")
        env = {**os.environ, "OPW_SYSTEM_ROOT": str(ROOT), "PATH": f"{self.bin}:{os.environ['PATH']}"}
        first = subprocess.Popen(["python3", str(SCRIPT)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(100):
            if started.exists():
                break
            time.sleep(0.1)
        self.assertTrue(started.exists())
        first.kill()
        first.wait()
        self.assertFalse(ended.exists())
        (self.bin / "next").write_text(made)
        (self.bin / "next").chmod(0o755)
        os.replace(self.bin / "next", self.bin / "update-initramfs")  # the one at work keeps its own
        self.stand_in("lsinitramfs", f'[ -e {ended} ] || touch {self.dir}/together; grep -q "^good" "$1" || exit 2; printf "init\\n"')
        self.grown(self.script(), FLEET_GB)
        self.assertFalse((self.dir / "together").exists())
        self.swap_moved()

    def test_stops_with_nothing_done_while_apt_is_at_work(self):
        self.lay_out(FLEET)
        self.bigger()
        table = sh("sfdisk", "--dump", self.device).stdout
        (ROOT / "var/lib/dpkg").mkdir(parents=True)
        for name in ("lock-frontend", "lock"):
            with open(ROOT / "var/lib/dpkg" / name, "a") as lock:
                fcntl.lockf(lock, fcntl.LOCK_EX)
                done = self.script()
                self.assertEqual((done.returncode, done.stderr), (1, "opw-system-disk: apt is installing something now: try again later\n"))
                self.assertEqual((self.swaps(), (ROOT / "etc/fstab").read_text(), sh("sfdisk", "--dump", self.device).stdout), ([self.part(5)], self.fstab, table))
                self.assertFalse(SWAPFILE.exists() or (ROOT / "var/lib/opw").exists() or (self.dir / "initramfs").exists())
        self.grown(self.script(), FLEET_GB)

    def test_keeps_what_others_wrote_meanwhile(self):
        """A volume added between two runs, whose line in fstab is its only way to be mounted, and a note in the resume file."""
        volume = "LABEL=opw-data /srv/data ext4 defaults,nofail 0 2\n"
        fstab, resume = ROOT / "etc/fstab", ROOT / "etc/initramfs-tools/conf.d/resume"
        tools = {tool: shutil.which(tool) for tool in ("sfdisk", "blkid")}

        def refused():
            self.stand_in("sfdisk", f'case "$*" in *--no-act*) echo "no" >&2; exit 1 ;; esac; exec {tools["sfdisk"]} "$@"')
            return "sfdisk failed: no"

        def hibernating():
            (ROOT / "etc/default").mkdir()
            (ROOT / "etc/default/grub").write_text('GRUB_CMDLINE_LINUX="resume=UUID=x"\n')
            return "swap is in the way, and is set up for hibernation"

        def in_the_way():
            self.stand_in("blkid", f'case "$*" in *"-s TYPE"*) echo ext4 ;; *) exec {tools["blkid"]} "$@" ;; esac')
            return "is in the way"

        for stops in (refused, hibernating, in_the_way):
            with self.subTest(stops=stops.__name__):
                self.lay_out(FLEET)
                self.bigger()
                self.killed("initramfs")
                for path, line in ((fstab, volume), (resume, "# a note\n")):
                    path.write_text(path.read_text() + line)
                words = stops()
                done = self.script()
                for tool in tools:
                    (self.bin / tool).unlink(missing_ok=True)
                self.assertEqual((done.returncode, words in done.stderr), (1, True), done.stderr)
                self.assertEqual((fstab.read_text(), resume.read_text()), (self.fstab + volume, self.resume + "# a note\n"))
                self.assertFalse(SWAPFILE.exists() or (ROOT / "var/lib/opw/system-disk.json").exists())  # nor is it left halfway
                if stops is not in_the_way:  # there the partition doesn't look like swap, so it isn't turned on
                    self.assertEqual(self.swaps(), [self.part(5)])
                shutil.rmtree(ROOT / "etc/default", ignore_errors=True)
                self.assertEqual(self.script().returncode, 0)
                self.assertEqual((fstab.read_text(), resume.read_text()), ("".join(self.fstab.splitlines(True)[:2]) + LINE + "\n" + volume, "RESUME=none\n# a note\n"))
                self.stop()

    def each_step(self, layout, steps, then, at_least=600, killed=lambda: None, started=lambda: None):
        for step in steps:
            for power in (True, False):
                with self.subTest(layout=layout[1], step=step, power=power):
                    self.lay_out(layout)
                    self.bigger()
                    self.killed(step)
                    self.assertGreaterEqual(self.read()["unused"], 0)
                    killed()
                    if not power:
                        self.restart()
                        self.assertEqual((ROOT / "kept").read_bytes(), self.kept)
                        started()
                    done = self.script()
                    self.assertEqual(done.returncode, 0, done.stderr)
                    self.whole(at_least)
                    then()
                    self.restart()
                    self.whole(at_least)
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
        for layout in (LVM_LOGICAL, LVM_GPT, LVM_WHOLE):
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
