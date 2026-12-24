#!/usr/bin/env python3
"""Grows an instance's root filesystem to its system disk, online, after vSphere made the disk bigger (SYSTEM-DISK-GROW).

    opw-system-disk          grows it; prints "changed" when it changed anything
    opw-system-disk --read   changes nothing; prints what it found as JSON:
                             {"layout", "disk", "unused": bytes behind root it would take, "why": why it can't, or null}
    opw-system-disk --table  changes nothing; prints the disk's partition table (sfdisk --dump), as it was before a run that
                             stopped halfway

What it can grow, by what is behind root on the disk:

  whole  no partition table: the filesystem is the disk
  last   root's partition is the last one
  lvm    root is a logical volume whose physical volume is the disk, or its last partition
  swap   only swap is behind root, in a partition of its own or in an extended one, as Debian's installer leaves it: the swap
         partition goes, root takes its place, and a swap file of the same size on root takes over

Anything else is refused with the reason, and nothing is touched. It never shrinks, moves or formats anything but the swap
file it makes, and never restarts the machine.

A swap partition is taken away in this order, each step written to disk before the next and safe to do again, so it may be
killed, or the machine lose its power, anywhere, and the next run finishes it (JOURNAL has what it needs for that). What the
machine starts with is right at every point:

  swapfile made under another name, then renamed, so a half-made one is never used
  swapon   so the machine is never without swap
  fstab    swaps on the swap file from now on, with nofail: a boot without it goes on, without swap
  swapoff  the partition: what is swapped out there goes to memory and the file
  resume   initramfs-tools no longer looks for the partition at boot
  table    one write takes the swap partition out and makes root's longer. On a DOS table that is one sector; a GPT has a
           copy of itself at the disk's end
  kernel   told the same, partition by partition, so nothing has to be unmounted
  grow     the filesystem, online: ext4 and XFS both take it up again after a crash

Until the table is written, whatever fails is put back as it was. When the disk is too full for the swap file, it is made
once root has grown, and resume comes last: then what is swapped out must fit in memory, the machine has no swap meanwhile,
and a boot in between waits half a minute for the old partition, then goes on.

OPW_SYSTEM_ROOT is where the system is mounted, for the tests only (ansible/tests/real_system_disk.py), and OPW_SYSTEM_DIE the
step after which it kills itself."""

import contextlib
import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(os.environ.get("OPW_SYSTEM_ROOT", "/"))
JOURNAL = ROOT / "var/lib/opw/system-disk.json"
TABLE = ROOT / "var/lib/opw/system-disk.table"  # the partition table as it was, for a repair by hand
SWAPFILE = "/swapfile-opw"
FSTAB = ROOT / "etc/fstab"
RESUME = ROOT / "etc/initramfs-tools/conf.d/resume"
MIB = 1024 * 1024
# Less than this behind root is alignment, or a GPT's copy, not room to grow. More is needed before swap is moved for it.
SPARE, SPARE_SWAP = 8 * MIB, 64 * MIB
# What must be left on root beside a swap file made before it grows: update-initramfs writes there too.
LEFT_FREE = 200 * MIB
EXTENDED = {"5", "f", "85"}
os.environ.update(LC_ALL="C", PATH=os.environ.get("PATH", "") + ":/usr/sbin:/sbin:/usr/bin:/bin")


class Refused(Exception):
    pass


def run(*argv, check=True, stdin=None):
    done = subprocess.run([str(a) for a in argv], input=stdin, capture_output=True, text=True, timeout=1800)
    if check and done.returncode != 0:
        said = (done.stderr or done.stdout).strip().splitlines()
        raise Refused(f"{argv[0]} failed: {said[-1] if said else done.returncode}")
    return done.stdout.strip() if check else done


def sectors(name):
    return int((Path("/sys/class/block") / name / "size").read_text())


def is_partition(name):
    return (Path("/sys/class/block") / name / "partition").exists()


def number_of(name):
    return int(re.search(r"(\d+)$", name)[1])


def partition_name(disk, number):
    return f"{disk}{'p' if disk[-1].isdigit() else ''}{number}"


def disk_of(name):
    return (Path("/sys/class/block") / name).resolve().parent.name


def durable(path, text, mode=0o600):
    """Written whole or not at all, and on the disk when this returns."""
    path.parent.mkdir(parents=True, exist_ok=True)
    new = path.with_name(path.name + ".opw-new")
    with open(new, "w") as f:
        if path.exists():
            shutil.copystat(path, new)
            had = path.stat()
            os.chown(new, had.st_uid, had.st_gid)
        else:
            os.chmod(new, mode)
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.replace(new, path)
    sync_folder(path.parent)


def sync_folder(folder):
    fd = os.open(folder, os.O_RDONLY)
    os.fsync(fd)
    os.close(fd)


class Layout:
    """What is on the system disk, from its partition table, the kernel and the filesystem."""

    def __init__(self, journal=None):
        self.journal = journal
        self.swaps, self.extended, self.partition, self.lv = [], None, None, None
        found = run("findmnt", "-no", "SOURCE,FSTYPE", "--mountpoint", ROOT).split()
        if len(found) != 2 or not found[0].startswith("/dev/"):
            raise Refused("where the root filesystem is can't be told")
        self.source, self.fstype = found[0], found[1]
        if self.fstype not in ("ext4", "xfs"):
            raise Refused(f"the root filesystem is {self.fstype}, which isn't grown here")
        holder = Path(self.source).resolve().name
        if (Path("/sys/class/block") / holder / "dm").exists():
            holder = self.physical_volume(holder)
        if is_partition(holder):
            self.disk, self.partition = disk_of(holder), holder
        else:
            self.disk = holder
        if self.disk.startswith(("dm-", "md")) or list((Path("/sys/class/block") / self.disk / "slaves").glob("*")):
            raise Refused("the root filesystem is on RAID or an encrypted disk")
        self.rescan()
        self.layout = "lvm" if self.lv else "whole"
        self.behind_root()

    def physical_volume(self, name):
        uuid = (Path("/sys/class/block") / name / "dm/uuid").read_text()
        if not uuid.startswith("LVM-"):
            raise Refused("the root filesystem is encrypted, or on something else that isn't LVM")
        found = run("lvs", "--reportformat", "json", "--units", "b", "--nosuffix", "-o", "vg_name,lv_name,segtype", self.source)
        parts = json.loads(found)["report"][0]["lv"]
        if len(parts) == 0 or any(p["segtype"] != "linear" for p in parts):
            raise Refused("the root logical volume isn't a plain one")
        self.lv = (parts[0]["vg_name"], parts[0]["lv_name"])
        found = run("pvs", "--reportformat", "json", "-o", "pv_name", "-S", f"vg_name={self.lv[0]}")
        volumes = json.loads(found)["report"][0]["pv"]
        if len(volumes) != 1:
            raise Refused(f"the volume group {self.lv[0]} is on more than one disk")
        self.pv = volumes[0]["pv_name"]
        return Path(self.pv).resolve().name

    def rescan(self):
        """The disk's size as vSphere has it now. It only makes the kernel look."""
        look = Path("/sys/class/block") / self.disk / "device/rescan"
        if look.exists():
            look.write_text("1")

    def behind_root(self):
        self.end = sectors(self.disk)
        if self.partition is None:
            self.unused = 0
            return
        table = json.loads(run("sfdisk", "--json", f"/dev/{self.disk}"))["partitiontable"]
        if table.get("sectorsize", 512) != 512:
            raise Refused("the disk's sectors aren't 512 bytes")
        self.label = table["label"]
        if self.label not in ("dos", "gpt"):
            raise Refused(f"its partition table is {self.label}")
        parts = table["partitions"]
        own = next((p for p in parts if Path(p["node"]).name == self.partition), None)
        if own is None:
            raise Refused("the partition table doesn't have the root partition")
        self.own = own
        if self.label == "dos" and self.end > 2**32:
            raise Refused("its partition table can't go beyond 2 TB")
        around = [p for p in parts if self.label == "dos" and p["type"].lower() in EXTENDED]
        self.extended = next((p for p in around if p["start"] < own["start"] < p["start"] + p["size"]), None)
        behind = [p for p in parts if p["start"] > own["start"]]
        self.swaps = [p for p in behind if p not in around]
        if self.lv is None:
            self.layout = "swap" if behind else "last"
        for p in self.swaps:
            name = Path(p["node"]).name
            if self.lv or self.extended:
                raise Refused(f"partition {name} is in the way")
            if run("blkid", "-p", "-o", "value", "-s", "TYPE", p["node"], check=False).stdout.strip() != "swap":
                raise Refused(f"partition {name} is in the way")
        self.gone = [p for p in behind if p in around] + self.swaps
        taken = own["start"] + own["size"] + sum(p["size"] for p in self.swaps)
        if behind and not self.swaps and self.layout == "swap":
            raise Refused("an empty extended partition is in the way")
        self.unused = max(0, self.end - taken) * 512
        if self.unused < SPARE:
            self.unused = 0

    def held(self):
        """Bytes under the filesystem, as the kernel has them."""
        return sectors(Path(self.source).resolve().name) * 512

    def filesystem(self):
        """The filesystem's own size in bytes."""
        if self.fstype == "xfs":
            found = re.search(r"^data\s.*?bsize=(\d+)\s+blocks=(\d+)", run("xfs_info", ROOT), re.M)
            return int(found[1]) * int(found[2])
        said = run("dumpe2fs", "-h", self.source)
        return int(re.search(r"^Block count:\s+(\d+)", said, re.M)[1]) * int(re.search(r"^Block size:\s+(\d+)", said, re.M)[1])

    def to_take(self):
        """What a run would give the filesystem. A volume group's own free space is its owner's, and isn't counted."""
        inside = 0
        if self.partition:
            inside = (self.own["size"] - sectors(self.partition)) * 512
        inside += self.held() - self.filesystem()
        if self.lv:  # what its physical volume wasn't given yet, but for the end that isn't a whole extent
            size, extent = (int(n) for n in run("pvs", "--noheadings", "--units", "b", "--nosuffix", "-o", "pv_size,vg_extent_size", self.pv).split())
            missing = sectors(Path(self.pv).resolve().name) * 512 - size
            inside += missing if missing > max(SPARE, 2 * extent) else 0
        total = self.unused + max(0, inside)
        return total if total >= (SPARE_SWAP if self.swaps else SPARE) else 0

    def swap_refusal(self):
        """Why the swap behind root can't be moved, or None. Asked before anything is, and again right before it is done."""
        if shutil.which("update-initramfs") is None:
            return "swap is in the way, and this system's boot files aren't made by initramfs-tools"
        cmdline = Path("/proc/cmdline").read_text()
        grub = ROOT / "etc/default/grub"
        settings = "\n".join(line for line in (grub.read_text() if grub.exists() else "").splitlines() if not line.lstrip().startswith("#"))
        if re.search(r"\bresume=", cmdline) or re.search(r"\bresume=", settings):
            return "swap is in the way, and is set up for hibernation"
        crypttab = ROOT / "etc/crypttab"
        names = self.names()
        for line in crypttab.read_text().splitlines() if crypttab.exists() else []:
            if not line.lstrip().startswith("#") and any(word in names for word in line.split()):
                return "swap is in the way, and is encrypted"
        if (ROOT / SWAPFILE.lstrip("/")).exists() and self.journal is None:
            return f"there is a {SWAPFILE} already"
        return None

    def names(self):
        """Every name fstab or crypttab may call the swap partitions by."""
        found = set()
        for p in self.swaps:
            found.add(p["node"])
            for tag in ("UUID", "LABEL", "PARTUUID", "PARTLABEL"):
                value = run("blkid", "-p", "-o", "value", "-s", {"PARTUUID": "PART_ENTRY_UUID", "PARTLABEL": "PART_ENTRY_NAME"}.get(tag, tag), p["node"], check=False).stdout.strip()
                if value:
                    found |= {f"{tag}={value}", f'{tag}="{value}"', f"/dev/disk/by-{tag.lower()}/{value}"}
            found |= {str(link) for link in Path("/dev/disk").glob("*/*") if link.resolve() == Path(p["node"]).resolve()}
        return found


def active_swaps():
    """Each swap in use: { its device or file: bytes swapped out to it }."""
    rows = [line.split() for line in Path("/proc/swaps").read_text().splitlines()[1:]]
    return {str(Path(row[0]).resolve()): int(row[3]) * 1024 for row in rows}


def step(name):
    if os.environ.get("OPW_SYSTEM_DIE") == name:
        os.kill(os.getpid(), signal.SIGKILL)


def reload_systemd():
    if shutil.which("systemctl"):
        run("systemctl", "daemon-reload", check=False)


# The table

def rewrite(layout, longer, gone=()):
    """Writes the table again with one partition as long as it can be, and without those gone. Nothing else in it changes."""
    device = f"/dev/{layout.disk}"
    was = run("sfdisk", "--dump", device)
    drop = {p["node"] for p in gone}
    lines = []
    for line in was.splitlines():
        node = line.split(" : ")[0].strip()
        if node in drop or line.startswith("last-lba:"):
            continue
        lines.append(re.sub(r"size=\s*\d+,\s*", "", line) if node == longer["node"] else line)
    wanted = "\n".join(lines) + "\n"
    quiet = ["sfdisk", "--force", "--no-reread", "--no-tell-kernel", "--wipe", "never", "--wipe-partitions", "never"]
    run(*quiet, "--no-act", device, stdin=wanted)
    run(*quiet, device, stdin=wanted)
    now = json.loads(run("sfdisk", "--json", device))["partitiontable"]["partitions"]
    if any(p["node"] in drop for p in now) or next(p for p in now if p["node"] == longer["node"])["size"] < longer["size"]:
        raise Refused("the partition table wasn't written as asked")


def save_table(layout):
    """Before anything of a run is written."""
    durable(TABLE, run("sfdisk", "--dump", f"/dev/{layout.disk}") + "\n")


def table_names(disk):
    return {Path(p["node"]).name for p in json.loads(run("sfdisk", "--json", f"/dev/{disk}"))["partitiontable"]["partitions"]}


def tell_kernel(layout, gone=()):
    """The kernel's own list of partitions, which it can't read again while the disk is in use. gone: their numbers."""
    device = f"/dev/{layout.disk}"
    for gone_number in sorted(gone, reverse=True):
        name = partition_name(layout.disk, gone_number)
        if not (Path("/sys/class/block") / name).exists():
            continue
        for _ in range(5):
            if run("partx", "--delete", "--nr", gone_number, device, check=False).returncode == 0:
                break
            time.sleep(1)
        else:
            raise Refused(f"the kernel still uses {name}, which the partition table no longer has: try again, or restart the instance")
    number = number_of(layout.partition)
    size = next(p for p in json.loads(run("sfdisk", "--json", device))["partitiontable"]["partitions"] if Path(p["node"]).name == layout.partition)["size"]
    if sectors(layout.partition) < size:
        run("partx", "--update", "--nr", number, device)
    if sectors(layout.partition) < size:
        raise Refused(f"the kernel didn't take {layout.partition}'s new size: restart the instance, then try again")


def settle():
    if shutil.which("udevadm"):
        run("udevadm", "settle", "--timeout=30", check=False)


# The filesystem

def free_extents(vg):
    return int(run("vgs", "--noheadings", "-o", "vg_free_count", vg))


def grow_volume(layout):
    """Takes what the physical volume gained, and no more: free space the group had before stays free."""
    vg, lv = layout.lv
    run("pvresize", layout.pv)
    step("pvresize")
    gained = free_extents(vg) - layout.journal["free"]
    if gained > 0:
        run("lvextend", "-l", f"+{gained}", f"{vg}/{lv}")
    step("lvextend")


def grow_filesystem(layout):
    if layout.held() - layout.filesystem() < 4096:
        return
    if layout.fstype == "xfs":
        run("xfs_growfs", ROOT)
    else:
        run("resize2fs", layout.source)
    step("grow")


# Swap

def move_swap(layout):
    journal = layout.journal
    if journal is None:
        size = sum(p["size"] for p in layout.swaps) * 512
        root = os.statvfs(ROOT)
        first = root.f_bavail * root.f_frsize >= size + LEFT_FREE
        if not first:
            fits_in_memory(layout)
        save_table(layout)
        journal = {"size": size, "first": first, "names": sorted(layout.names()), "gone": [number_of(p["node"]) for p in layout.gone],  # by number: after a restart the disk may have another name
                   "fstab": FSTAB.read_text() if FSTAB.exists() else "", "resume": RESUME.read_text() if RESUME.exists() else None}
        durable(JOURNAL, json.dumps(journal))
        layout.journal = journal
    step("journal")
    if layout.swaps:  # still in the table
        try:
            if journal["first"]:
                swap_to_file(journal)
            fstab_to_file({**journal, "names": {*journal["names"], *layout.names()}})
            step("fstab")
            for p in layout.swaps:
                if str(Path(p["node"]).resolve()) in active_swaps():
                    run("swapoff", p["node"])
            step("swapoff")
            if journal["first"]:
                forget_resume()
            rewrite(layout, layout.own, layout.gone)
        except (Refused, OSError):
            if all(Path(p["node"]).name in table_names(layout.disk) for p in layout.gone):
                put_back(layout)  # nothing was taken away
            raise
        step("table")


def fits_in_memory(layout):
    used = sum(size for device, size in active_swaps().items() if device in {str(Path(p["node"]).resolve()) for p in layout.swaps})
    room = int(re.search(r"^MemAvailable:\s+(\d+)", Path("/proc/meminfo").read_text(), re.M)[1]) * 1024
    if used + 128 * MIB > room:
        raise Refused(f"there is no room on it for a swap file, and {used // MIB} MB is swapped out, which doesn't fit in memory now")


def put_back(layout):
    """The swap partition is still there: used as before."""
    journal = layout.journal
    durable(FSTAB, journal["fstab"], 0o644)
    reload_systemd()
    for p in layout.swaps:
        if str(Path(p["node"]).resolve()) not in active_swaps():
            run("swapon", p["node"], check=False)
    path = ROOT / SWAPFILE.lstrip("/")
    if str(path.resolve()) in active_swaps():
        run("swapoff", path)
    for made in (path, path.with_name(path.name + ".opw-new")):
        made.unlink(missing_ok=True)
    if (RESUME.read_text() if RESUME.exists() else None) != journal["resume"]:
        if journal["resume"] is None:
            RESUME.unlink()
        else:
            durable(RESUME, journal["resume"], 0o644)
        run("update-initramfs", "-u", "-k", "all", check=False)
    JOURNAL.unlink()


def fstab_to_file(journal):
    line = f"{SWAPFILE} none swap sw,nofail 0 0"
    kept = []
    for had in (FSTAB.read_text() if FSTAB.exists() else "").splitlines():
        words = had.split()
        if had.strip() == line or (len(words) >= 3 and words[2] == "swap" and words[0] in journal["names"]):
            continue
        kept.append(had)
    text = "\n".join([*kept, line]) + "\n"
    if not FSTAB.exists() or FSTAB.read_text() != text:
        durable(FSTAB, text, 0o644)
        reload_systemd()


def swap_to_file(journal):
    path = ROOT / SWAPFILE.lstrip("/")
    if not path.exists():
        new = path.with_name(path.name + ".opw-new")
        new.unlink(missing_ok=True)
        fd = os.open(new, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        try:
            os.posix_fallocate(fd, 0, journal["size"])
            os.fsync(fd)
        finally:
            os.close(fd)
        run("mkswap", new)
        if shutil.which("selinuxenabled") and run("selinuxenabled", check=False).returncode == 0:
            run("chcon", "-t", "swapfile_t", new)
        with open(new, "rb") as f:
            os.fsync(f.fileno())
        os.replace(new, path)
        sync_folder(path.parent)
    step("swapfile")
    if str(path.resolve()) not in active_swaps():
        run("swapon", path)
    step("swapon")


def forget_resume():
    if not RESUME.exists() or RESUME.read_text() != "RESUME=none\n":
        durable(RESUME, "RESUME=none\n", 0o644)
    step("resume")
    run("update-initramfs", "-u", "-k", "all")
    step("initramfs")


def grow():
    journal = json.loads(JOURNAL.read_text()) if JOURNAL.exists() else None
    with locked(Layout(journal).disk):
        layout = Layout(journal)  # as it is now that nothing else changes it
        if journal is None and layout.to_take() == 0:
            return False
        moving = grow_partition(layout)
    settle()
    if layout.lv:
        grow_volume(layout)
    grow_filesystem(layout)
    if moving:
        swap_to_file(layout.journal)
        if not layout.journal["first"]:
            forget_resume()
    JOURNAL.unlink(missing_ok=True)
    return True


@contextlib.contextmanager
def locked(disk):
    """The lock growpart takes too, which the images' own grow-root timer runs, and which keeps udev from looking meanwhile."""
    with open(f"/dev/{disk}", "rb") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        yield


def grow_partition(layout):
    """Makes the root partition longer, in the table and in the kernel. Whether swap is moved for it."""
    journal = layout.journal
    moving = layout.layout == "swap" or (journal is not None and "gone" in journal)
    if moving:
        why = layout.swap_refusal() if layout.swaps else None
        if why:
            raise Refused(why)
        move_swap(layout)
        layout_gone = layout.journal["gone"]
    else:
        layout_gone = ()
        if layout.lv and journal is None:
            save_table(layout)
            layout.journal = {"free": free_extents(layout.lv[0])}
            durable(JOURNAL, json.dumps(layout.journal))
            step("journal")
        if layout.partition and layout.unused:
            if not layout.lv:
                save_table(layout)
            if layout.extended:
                rewrite(layout, layout.extended)  # first, so that the partition in it is never longer than it
                step("extended")
            rewrite(layout, layout.own)
            step("table")
    if layout.partition:
        tell_kernel(layout, layout_gone)
        step("kernel")
    return moving


def read():
    journal = json.loads(JOURNAL.read_text()) if JOURNAL.exists() else None
    found = {"layout": None, "disk": None, "unused": 0, "why": None}
    try:
        layout = Layout(journal)
        found.update(layout=layout.layout, disk=layout.disk, unused=layout.to_take())
        if layout.swaps:
            found["why"] = layout.swap_refusal()
        if journal is not None:  # a run that stopped halfway: there is something to finish
            found["unused"] = max(found["unused"], SPARE)
    except Refused as why:
        found["why"] = str(why)
    return found


def table():
    if JOURNAL.exists() and TABLE.exists():
        return TABLE.read_text().strip()
    try:
        layout = Layout()
        return run("sfdisk", "--dump", f"/dev/{layout.disk}") if layout.partition else ""
    except Refused:
        return ""


def main():
    if os.geteuid() != 0:
        sys.exit("opw-system-disk: run it as root")
    if sys.argv[1:] == ["--read"]:
        print(json.dumps(read()))
        return
    if sys.argv[1:] == ["--table"]:
        print(table())
        return
    if sys.argv[1:]:
        sys.exit("opw-system-disk: takes --read, --table or nothing")
    lock = open("/run/opw-system-disk.lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        if grow():
            print("changed")
    except (Refused, OSError) as why:
        sys.exit(f"opw-system-disk: {why}")


if __name__ == "__main__":
    main()
