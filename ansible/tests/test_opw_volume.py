"""roles/volumes/files/opw-volume.sh (VOLUME-DISKS): which disk it takes, when it formats one, and what it refuses.
The block-device tools are stand-ins answering from a world of the test's own, under OPW_VOLUME_ROOT; the script runs
in /bin/sh as it does on an instance. Nothing here touches this machine's disks, fstab or mounts."""
import fcntl
import json
import os
import stat
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "roles/volumes/files/opw-volume.sh"
MIB = 1048576

# One stand-in for every tool the script asks about disks, mounts and filesystems: it reads and writes the world file.
FAKE = textwrap.dedent('''\
    #!PYTHON
    import json, os, shutil, subprocess, sys
    tool, args = os.path.basename(sys.argv[0]), sys.argv[1:]
    path = os.environ["OPW_FAKE_WORLD"]
    world = json.load(open(path))
    world["calls"].append([tool, *args])
    devices, root = world["devices"], os.environ["OPW_VOLUME_ROOT"]
    def save():
        json.dump(world, open(path, "w"))
    def device(name):
        return devices.get(os.path.realpath(name), {})
    code = 0
    if tool == "findmnt":
        point = args[-1]
        if args[-2:] == ["-o", "TARGET,SOURCE"]:
            code = 1 if world.get("findmnt_fails") else 0
            if not code:
                print("\\n".join(f"{target.replace(' ', chr(92) + 'x20')} {source}" for target, source in world["mounts"].items()))
        elif args[0] == "-rn":
            code = 0 if point in world["mounts"] else 1
        else:
            print(world["mounts"].get(point, ""))
    elif tool == "lsblk":
        if world.get("lsblk_fails") and args[0] == "-rno":
            code = 1
        elif args[0] == "-no" and args[1] == "PKNAME":
            print(device(args[2]).get("pkname", ""))
        elif args[:2] == ["-dno", "MAJ:MIN"]:
            print("  8:16 ")
        elif args[0] == "-dno":
            print(device(args[2]).get("kind", "disk"))
        elif args[0] == "-no" and args[1] == "NAME":
            print("\\n".join(["disk"] + ["part"] * device(args[2]).get("parts", 0)))
        elif args[0] == "-rno":
            print("\\n".join(d.get("label") or "" for d in devices.values()))
    elif tool == "blkid" and args[0] in ("-L", "-U"):
        key = "label" if args[0] == "-L" else "uuid"
        named = [n for n, d in devices.items() if d.get(key) == args[1]]
        print("\\n".join(named))
        code = 0 if named else 2
    elif tool == "blkid":
        found = device(args[-1])
        code = found.get("blkid", 0 if found.get("type") else 2)
        if code == 0 and "-s" in args:
            print(found.get(args[args.index("-s") + 1].lower()) or "")
    elif tool == "wipefs":
        print(device(args[-1]).get("wipefs", ""), end="")
        code = device(args[-1]).get("wipefs_rc", 0)
    elif tool == "blockdev":
        print(os.path.getsize(os.path.realpath(args[-1])))
    elif tool == "mkfs.ext4":
        found = device(args[-1])
        found.update(type="ext4", label=args[args.index("-L") + 1], wipefs="ext4 sig", blocks=100)
        save()
    elif tool == "mount" and args[0] == "--bind":  # the system disk's own folder, which the test's one folder can't be both of
        os.makedirs(os.path.join(args[2], "data"))
        for name in world.get("below", []):
            open(os.path.join(args[2], "data", name), "w").close()
        code = 1 if world.get("bind_fails") else 0
    elif tool == "mount":
        label = next(line.split()[0][6:] for line in open(root + "/etc/fstab") if line.split()[1:2] == [args[0]])
        world["mounts"][args[0]] = next(n for n, d in devices.items() if d.get("label") == label)
        save()
    elif tool == "umount":
        if chr(92) + "x" in args[0]:
            print(f"umount: {args[0]}: not mounted.", file=sys.stderr)
            code = 32
        elif world.get("busy"):
            print("umount: target is busy.", file=sys.stderr)
            code = 32
        elif not world.get("umount_keeps"):
            world["mounts"].pop(args[0], None)
    elif tool == "dumpe2fs":
        print("Block count:              %d" % device(args[-1]).get("blocks", 0))
    elif tool == "resize2fs":
        found = device(args[-1])
        found["blocks"] = found.get("grow_to", found.get("blocks", 0))
        save()
    elif tool == "chattr":
        world["closed"] = args[0] == "+i"
        code = 1 if world.get("chattr_fails") else 0
    elif tool == "lsattr":
        print(("----i---------e-------" if world.get("closed") else "--------------e-------") + " " + args[-1])
    elif tool == "docker":
        code = 0 if world.get("containers", {}).get(args[-1]) else 1
        print("/" + world["containers"][args[-1]] if code == 0 else "")
    elif tool == "python3" and "O_EXCL" in args[1]:  # the exclusive open; claimed: how often it fails still
        if world.get("cant_open"):
            print(world["cant_open"])
            code = 1
        elif world.get("claimed"):
            world["claimed"] -= 1
            code = 16
    elif tool == "python3":
        for pid in world.get("users", []):
            print(pid)
    elif tool == "losetup":
        print("\\n".join(world.get("loops", [])))
    elif tool == "systemctl" and world.get("mounts_back"):
        world["mounts"]["/srv/data"] = world["mounts_back"]
    elif tool == "unshare":  # its own mounts go with it
        save()
        code = subprocess.call(args[3:])
        shutil.rmtree(os.path.join(root, "run/opw-volume.below/data"), ignore_errors=True)
        sys.exit(code)
    save()
    sys.exit(code)
''').replace("PYTHON", sys.executable)
TOOLS = ["findmnt", "lsblk", "blkid", "wipefs", "blockdev", "mkfs.ext4", "mount", "umount", "dumpe2fs", "resize2fs", "udevadm", "systemctl", "chattr", "lsattr", "docker", "python3", "unshare", "losetup"]
UNMOUNT = ROOT / "roles/volumes/files/opw-volume-unmount.sh"


class OpwVolumeTest(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(subprocess.run, ["rm", "-rf", str(self.dir)], check=True)
        self.root = self.dir / "root"
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        fake = self.bin / "fake"
        fake.write_text(FAKE)
        fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
        for tool in TOOLS:
            (self.bin / tool).symlink_to(fake)
        for folder in ("dev/disk/by-path", "etc", "srv", "sys/class/scsi_host/host0"):
            (self.root / folder).mkdir(parents=True)
        (self.root / "sys/class/scsi_host/host0/scan").write_text("")
        (self.root / "etc/fstab").write_text("UUID=1234 / ext4 errors=remount-ro 0 1\n")
        self.world = {"mounts": {"/": str(self.root / "dev/sda1")}, "devices": {}, "calls": []}
        self.disk("sda", "pci-0000:03:00.0-scsi-0:0:0:0", label="")
        self.device("sda1", kind="part", pkname="sda", type="ext4")
        self.disk("sdb", "pci-0000:03:00.0-scsi-0:0:1:0")

    def disk(self, name, path, data=b"", size=4 * MIB, **found):
        dev = self.root / "dev" / name
        with open(dev, "wb") as f:
            f.truncate(size)
            f.write(data)
        (self.root / "dev/disk/by-path" / path).symlink_to(dev)
        self.world["devices"][str(dev)] = found
        return str(dev)

    def device(self, name, **found):
        (self.root / "dev" / name).write_bytes(b"")
        self.world["devices"][str(self.root / "dev" / name)] = found

    def found(self, name):
        return self.world["devices"][str(self.root / "dev" / name)]

    def run_script(self, name="data", unit="1", timeout=None, script=SCRIPT):
        (self.dir / "world.json").write_text(json.dumps(self.world))
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}", OPW_VOLUME_ROOT=str(self.root), OPW_FAKE_WORLD=str(self.dir / "world.json"))
        argv = ["/bin/sh", str(script), name] + ([unit] if script == SCRIPT else [])
        result = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=timeout)
        self.world = json.loads((self.dir / "world.json").read_text())
        return result

    def formatted(self):
        return [c for c in self.world["calls"] if c[0] == "mkfs.ext4"]

    def test_formats_a_blank_disk_mounts_it_by_label_and_is_idempotent(self):
        result = self.run_script()
        self.assertEqual((result.returncode, result.stdout), (0, "changed\n"), result.stderr)
        self.assertEqual(self.formatted(), [["mkfs.ext4", "-q", "-L", "opw-data", str(self.root / "dev/sdb")]])
        self.assertIn("LABEL=opw-data /srv/data ext4 defaults,nofail 0 2\n", (self.root / "etc/fstab").read_text())
        self.assertEqual(self.world["mounts"]["/srv/data"], str(self.root / "dev/sdb"))
        self.assertEqual((self.root / "sys/class/scsi_host/host0/scan").read_text(), "- - -\n")
        again = self.run_script()
        self.assertEqual((again.returncode, again.stdout), (0, ""), again.stderr)
        self.assertEqual(len(self.formatted()), 1)
        self.assertEqual((self.root / "etc/fstab").read_text().count("opw-data"), 1)

    def test_grows_the_filesystem_and_says_so(self):
        self.found("sdb").update(type="ext4", label="opw-data", wipefs="ext4 sig", blocks=100, grow_to=200)
        result = self.run_script()
        self.assertEqual((result.returncode, result.stdout), (0, "changed\n"), result.stderr)
        self.assertEqual(self.formatted(), [])

    def test_never_formats_a_disk_with_anything_on_it(self):
        cases = {
            "a filesystem": dict(type="xfs", label="old", wipefs="xfs sig"),
            "partitions": dict(parts=1, blkid=2),
            "GPT with no partitions": dict(type=None, pttype="gpt", blkid=0, wipefs="gpt sig"),
            "a signature only wipefs lists (blkid exit 2)": dict(blkid=2, wipefs="iso9660 sig"),
            "an ambivalent result (blkid exit 8)": dict(blkid=8),
            "a usage error (blkid exit 4)": dict(blkid=4),
            "wipefs failing": dict(blkid=2, wipefs_rc=1),
        }
        for words, found in cases.items():
            with self.subTest(words):
                self.setUp()
                self.found("sdb").update(found)
                result = self.run_script()
                self.assertEqual(result.returncode, 1, words)
                self.assertIn("left alone", result.stderr, words)
                self.assertEqual(self.formatted(), [], words)

    def test_never_formats_data_that_no_tool_recognises(self):
        for at in ("start", "end"):
            with self.subTest(at):
                self.setUp()
                dev = self.root / "dev/sdb"
                with open(dev, "r+b") as f:
                    f.seek(0 if at == "start" else 4 * MIB - 512)
                    f.write(b"data")
                result = self.run_script()
                self.assertEqual(result.returncode, 1)
                self.assertEqual(self.formatted(), [])

    def test_never_formats_a_disk_under_2_mib(self):
        with open(self.root / "dev/sdb", "wb") as f:
            f.truncate(MIB)
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.formatted(), [])

    def test_finds_a_unit_past_the_controllers_target(self):
        self.disk("sdi", "pci-0000:03:00.0-scsi-0:0:8:0")  # target 8: the provider's unit_number 7
        self.disk("sdp", "pci-0000:03:00.0-scsi-0:0:15:0")
        result = self.run_script(name="logs", unit="8")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.formatted(), [["mkfs.ext4", "-q", "-L", "opw-logs", str(self.root / "dev/sdi")]])
        result = self.run_script(name="last", unit="15")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.formatted()[-1], ["mkfs.ext4", "-q", "-L", "opw-last", str(self.root / "dev/sdp")])

    def test_finds_the_system_disk_under_lvm(self):
        self.world["mounts"]["/"] = str(self.root / "dev/dm-0")
        self.device("dm-0", kind="lvm", pkname="sda2")
        self.device("sda2", kind="part", pkname="sda")
        self.assertEqual(self.run_script().returncode, 0)
        self.device("dm-0", kind="lvm", pkname="")
        self.assertIn("can't find the system disk under /", self.run_script().stderr)

    def test_refuses_a_partition_at_the_unit(self):
        self.found("sdb").update(kind="part")
        result = self.run_script()
        self.assertIn("isn't a whole disk", result.stderr)
        self.assertEqual(self.formatted(), [])

    def test_stops_when_lsblk_cant_list_labels(self):
        self.world["lsblk_fails"] = True
        result = self.run_script()
        self.assertIn("lsblk couldn't list the disks' labels", result.stderr)
        self.assertEqual(self.formatted(), [])

    def test_waits_for_another_run(self):
        (self.root / "run").mkdir()
        with open(self.root / "run/opw-volume.lock", "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaises(subprocess.TimeoutExpired):
                self.run_script(timeout=2)
            self.assertEqual(self.formatted(), [])

    def test_refuses_another_label_or_type(self):
        for found in (dict(type="ext4", label="opw-logs", wipefs="ext4 sig"), dict(type="btrfs", label="opw-data", wipefs="btrfs sig")):
            with self.subTest(found):
                self.setUp()
                self.found("sdb").update(found)
                result = self.run_script()
                self.assertEqual(result.returncode, 1)
                self.assertIn("not ext4 labelled opw-data: left alone", result.stderr)

    def test_takes_the_unit_on_the_system_disks_controller_only(self):
        self.disk("sdc", "pci-0000:0b:00.0-scsi-0:0:1:0")  # another controller's unit 1
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.formatted(), [["mkfs.ext4", "-q", "-L", "opw-data", str(self.root / "dev/sdb")]])

    def test_refuses_no_disk_at_the_unit_or_no_system_controller(self):
        result = self.run_script(unit="2")
        self.assertEqual(result.returncode, 1)
        self.assertIn("no disk at SCSI unit 2", result.stderr)
        self.found("sda1").update(pkname="sdz")
        result = self.run_script()
        self.assertIn("can't find the system disk's SCSI controller", result.stderr)

    def test_refuses_a_conflicting_fstab_line_a_duplicate_label_and_a_full_mount_point(self):
        (self.root / "etc/fstab").write_text("/dev/sdx /srv/data ext4 defaults 0 2\n")
        result = self.run_script()
        self.assertIn("/etc/fstab already mounts opw-data or /srv/data otherwise", result.stderr)
        self.setUp()
        self.disk("sdc", "pci-0000:03:00.0-scsi-0:0:2:0", type="ext4", label="opw-data", wipefs="ext4 sig")
        result = self.run_script()
        self.assertIn("another disk is labelled opw-data already", result.stderr)
        self.assertEqual(self.formatted(), [])
        self.setUp()
        self.found("sdb").update(type="ext4", label="opw-data", wipefs="ext4 sig")
        self.disk("sdc", "pci-0000:03:00.0-scsi-0:0:2:0", type="ext4", label="opw-data", wipefs="ext4 sig")
        self.assertIn("more than one disk is labelled opw-data", self.run_script().stderr)
        self.setUp()
        (self.root / "srv/data").mkdir()
        (self.root / "srv/data/kept").write_text("x")
        result = self.run_script()
        self.assertIn("/srv/data isn't empty", result.stderr)
        self.assertNotIn("/srv/data", self.world["mounts"])

    def test_refuses_a_mount_point_mounted_from_another_disk(self):
        self.found("sdb").update(type="ext4", label="opw-data", wipefs="ext4 sig")
        (self.root / "etc/fstab").write_text("LABEL=opw-data /srv/data ext4 defaults,nofail 0 2\n")
        self.world["mounts"]["/srv/data"] = str(self.root / "dev/sda1")
        self.assertIn("is mounted from another disk", self.run_script().stderr)

    def test_refuses_names_and_units_it_doesnt_take(self):
        for name, unit in (("Data", "1"), ("-x", "1"), ("x-", "1"), ("1x", "1"), ("averylongname", "1"), ("data", "7"), ("data", "0"), ("data", "16")):
            with self.subTest((name, unit)):
                self.assertEqual(self.run_script(name, unit).returncode, 2)


    # opw-volume-unmount.sh: before a volume's Delete is applied (VOLUME-DISKS part 3).
    def unmount(self, name="data", folders=(), options=()):
        (self.dir / "world.json").write_text(json.dumps(self.world))
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}", OPW_VOLUME_ROOT=str(self.root), OPW_FAKE_WORLD=str(self.dir / "world.json"))
        result = subprocess.run(["/bin/sh", str(UNMOUNT), *options, name, *folders], env=env, capture_output=True, text=True)
        self.world = json.loads((self.dir / "world.json").read_text())
        return result

    def umounts(self):
        return [c[1] for c in self.world["calls"] if c[0] == "umount"]

    # VOLUME-ROLES: a service's data placed on the volume keeps it mounted, whatever the services files say now.
    def test_unmount_refuses_a_volume_whose_catalog_folders_hold_anything(self):
        self.assertEqual(self.run_script().returncode, 0)
        folders = ("docker", "postgresql")
        (self.root / "srv/data/postgresql/17").mkdir(parents=True)
        (self.root / "srv/data/docker").mkdir()
        (self.root / "srv/data/docker/overlay2").write_text("")
        result = self.unmount(folders=folders)
        self.assertEqual(result.returncode, 1)
        self.assertIn("/srv/data/docker holds a service's data: left alone", result.stderr)
        self.assertIn("/srv/data", self.world["mounts"])
        self.assertIn("LABEL=opw-data /srv/data", (self.root / "etc/fstab").read_text())
        (self.root / "srv/data/docker/overlay2").unlink()
        (self.root / "srv/data/postgresql/17/PG_VERSION").write_text("17\n")
        self.assertIn("/srv/data/postgresql holds a service's data", self.unmount(folders=folders).stderr)
        (self.root / "srv/data/postgresql/17/PG_VERSION").unlink()
        (self.root / "srv/data/postgresql/17").rmdir()
        result = self.unmount(folders=folders)  # empty folders: nothing placed is left
        self.assertEqual((result.returncode, result.stdout), (0, "changed\n"), result.stderr)
        for folder in ("../etc", "a/./b", "a//b", "A"):
            self.assertEqual(self.unmount(folders=(folder,)).returncode, 2, folder)

    # Review of d8552d40: the folders are read only on the volume's own filesystem at /srv/<name>, never on the system
    # disk under an empty mount point.
    def test_unmount_checks_the_folders_only_with_the_volume_mounted_at_its_mount_point(self):
        self.assertEqual(self.run_script().returncode, 0)
        sdb = self.world["mounts"].pop("/srv/data")
        folders = ("docker", "postgresql")
        for mounts, why in [({}, "not mounted"), ({"/mnt/elsewhere": sdb}, "mounted elsewhere"),
                            ({"/srv/data": sdb + "[/backup]"}, "a folder on it bound there")]:
            with self.subTest(why):
                self.world["mounts"] = {"/": self.world["mounts"]["/"], **mounts}
                result = self.unmount(folders=folders)
                self.assertEqual(result.returncode, 1)
                self.assertIn("can't check its data: opw-data isn't mounted at /srv/data: left alone", result.stderr)
                self.assertEqual(self.umounts(), [])
                self.assertIn("LABEL=opw-data /srv/data", (self.root / "etc/fstab").read_text())
        self.world["mounts"] = {"/": self.world["mounts"]["/"]}
        result = self.unmount()  # no folders to check: a volume not mounted only loses its fstab line
        self.assertEqual((result.returncode, result.stdout), (0, "changed\n"), result.stderr)

    def test_unmount_refuses_a_folder_it_cant_read_or_that_isnt_one(self):
        self.assertEqual(self.run_script().returncode, 0)
        (self.root / "srv/data/docker").mkdir(parents=True)
        (self.root / "srv/data/postgresql").write_text("")
        result = self.unmount(folders=("postgresql",))
        self.assertEqual(result.returncode, 1)
        self.assertIn("/srv/data/postgresql isn't a folder: left alone", result.stderr)
        (self.bin / "ls").write_text("#!/bin/sh\necho 'ls: cannot open directory' >&2\nexit 2\n")
        (self.bin / "ls").chmod(0o755)
        result = self.unmount(folders=("docker",))  # an ls that fails is never read as an empty folder
        self.assertEqual(result.returncode, 1)
        self.assertIn("couldn't read /srv/data/docker: left alone", result.stderr)
        self.assertIn("/srv/data", self.world["mounts"])

    def test_unmount_unmounts_and_drops_the_fstab_line_and_is_idempotent(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.assertIn("/srv/data", self.world["mounts"])
        result = self.unmount()
        self.assertEqual((result.returncode, result.stdout), (0, "changed\n"), result.stderr)
        self.assertNotIn("/srv/data", self.world["mounts"])
        self.assertNotIn("opw-data", (self.root / "etc/fstab").read_text())
        self.assertIn("UUID=1234 / ext4", (self.root / "etc/fstab").read_text())
        again = self.unmount()
        self.assertEqual((again.returncode, again.stdout), (0, ""), again.stderr)

    def test_unmount_stops_when_the_volume_is_busy_and_keeps_fstab(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.world["busy"] = True
        result = self.unmount()
        self.assertEqual(result.returncode, 1)
        self.assertIn("couldn't unmount /srv/data: something still uses it", result.stderr)
        self.assertIn("LABEL=opw-data /srv/data", (self.root / "etc/fstab").read_text())

    def test_unmount_unmounts_the_label_wherever_it_is_mounted_and_checks_none_is_left(self):
        self.assertEqual(self.run_script().returncode, 0)
        sdb = self.world["mounts"]["/srv/data"]
        self.world["mounts"]["/mnt/old copy"] = sdb + "[/backup]"  # a bind of a folder on it, elsewhere, findmnt escaping its space
        result = self.unmount()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(self.world["mounts"]), ["/"])
        umounts = self.umounts()
        self.assertEqual(umounts, ["/srv/data", "/mnt/old copy"])
        self.assertEqual(os.stat(self.root / "etc/fstab").st_mode & 0o777, 0o644)
        self.assertIn(["systemctl", "daemon-reload"], self.world["calls"])

    def test_unmount_leaves_a_foreign_mount_at_the_mount_point_alone(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.world["mounts"]["/srv/data"] = "nas.example.net:/export"
        fstab = (self.root / "etc/fstab").read_text()
        result = self.unmount()
        self.assertEqual(result.returncode, 1)
        self.assertIn("/srv/data is mounted from nas.example.net:/export, not opw-data's disk: left alone", result.stderr)
        self.assertEqual(self.umounts(), [])
        self.assertEqual((self.root / "etc/fstab").read_text(), fstab)
        (self.root / "etc/fstab").write_text("UUID=1234 / ext4 errors=remount-ro 0 1\n")
        self.found("sdb")["label"] = ""  # no disk has the label: anything at the mount point is foreign
        self.assertIn("not opw-data's disk", self.unmount().stderr)

    def test_unmount_stops_when_the_mounts_cant_be_listed_or_no_disk_has_the_label(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.world["findmnt_fails"] = True
        result = self.unmount()
        self.assertEqual(result.returncode, 1)
        self.assertIn("couldn't list the mounts: nothing was unmounted", result.stderr)
        self.assertIn("/srv/data", self.world["mounts"])
        self.assertIn("LABEL=opw-data /srv/data", (self.root / "etc/fstab").read_text())
        self.world["findmnt_fails"] = False
        self.found("sdb")["label"] = ""
        self.assertIn("no disk has the label opw-data, though /etc/fstab mounts it", self.unmount().stderr)

    def test_unmount_refuses_other_fstab_lines_on_the_disk_or_the_mount_point(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.found("sdb")["uuid"] = "5e1f"
        mine = (self.root / "etc/fstab").read_text()
        for extra, words in [("/srv/data/www /var/www none bind 0 0", "binds /srv/data/www, on opw-data, at /var/www"),
                             ("tmpfs /srv/data/cache tmpfs defaults 0 0", "mounts tmpfs at /srv/data/cache, on opw-data"),
                             ("UUID=5e1f /mnt/data ext4 defaults 0 2", "mounts opw-data's disk as UUID=5e1f at /mnt/data"),
                             (f"{self.root}/dev/sdb /mnt/raw ext4 defaults 0 2", "mounts opw-data's disk as")]:
            (self.root / "etc/fstab").write_text(mine + extra + "\n")
            result = self.unmount()
            self.assertEqual(result.returncode, 1, extra)
            self.assertIn(words, result.stderr, extra)
            self.assertIn("/srv/data", self.world["mounts"], extra)  # refused before anything is unmounted
        (self.root / "etc/fstab").write_text(mine + "UUID=0000 /mnt/other ext4 defaults 0 2\n# /srv/data/x /y none bind\n")
        self.assertEqual(self.unmount().returncode, 0)

    def test_unmount_stops_when_the_label_is_still_mounted(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.world["umount_keeps"] = True
        result = self.unmount()
        self.assertEqual(result.returncode, 1)
        self.assertIn("opw-data is still mounted at /srv/data", result.stderr)
        self.assertIn("LABEL=opw-data /srv/data", (self.root / "etc/fstab").read_text())

    def test_unmount_refuses_an_fstab_line_it_didnt_write_and_names_it_doesnt_take(self):
        self.assertEqual(self.run_script().returncode, 0)
        (self.root / "etc/fstab").write_text("LABEL=opw-data /srv/data ext4 defaults,nofail 0 2\nLABEL=opw-data /mnt/other ext4 defaults 0 2\n")
        self.assertIn("mounts opw-data otherwise", self.unmount().stderr)
        self.assertIn("/srv/data", self.world["mounts"])  # checked before anything is unmounted
        self.assertIn("LABEL=opw-data /srv/data", (self.root / "etc/fstab").read_text())
        for name in ("Data", "x-", "averylongname"):
            self.assertEqual(self.unmount(name).returncode, 2, name)

    # Before a Detach (VOLUME-DELETE-ATTACHED). What real mounts do is real_volume_unmount.py's.
    def process(self, pid, comm, mounts=True, container=None):
        folder = self.root / "proc" / str(pid)
        folder.mkdir(parents=True)
        (folder / "comm").write_text(comm + "\n")
        (folder / "cgroup").write_text(f"0::/system.slice/docker-{container}.scope\n" if container else "0::/init.scope\n")
        (folder / "mountinfo").write_text("21 1 8:1 / / rw - ext4 /dev/sda1 rw\n" + ("33 21 8:16 / /var/data rw - ext4 /dev/sdb rw\n" if mounts else ""))

    def test_prove_closes_the_folder_underneath_and_the_next_mount_opens_it(self):
        self.assertEqual(self.run_script().returncode, 0)
        result = self.unmount(options=("--prove",))
        self.assertEqual((result.returncode, result.stdout), (0, "changed\n"), result.stderr)
        self.assertTrue(self.world["closed"])
        order = [c[:2] for c in self.world["calls"]]
        self.assertLess(order.index(["chattr", "+i"]), order.index(["umount", "/srv/data"]))  # no moment when it is open
        self.assertFalse((self.root / "run/opw-volume.below").exists())
        self.assertEqual(self.run_script().stdout, "changed\n")
        self.assertFalse(self.world["closed"])
        self.assertFalse((self.root / "run/opw-volume.below").exists())
        self.assertEqual([c for c in self.world["calls"] if c[0] == "umount"], [["umount", "/srv/data"]])  # and never -R

    def test_prove_stops_before_the_unmount_when_it_cant_close_the_folder(self):
        self.assertEqual(self.run_script().returncode, 0)
        for world, words in [({"below": ["stray"]}, "on the system disk, under the volume, isn't empty"), ({"bind_fails": True}, "couldn't look under /srv/data"),
                             ({"chattr_fails": True}, "couldn't close /srv/data on the system disk")]:
            self.world.update({"below": [], "bind_fails": False, "chattr_fails": False, **world})
            result = self.unmount(options=("--prove",))
            self.assertEqual(result.returncode, 1, words)
            self.assertIn(words, result.stderr)
            self.assertIn("/srv/data", self.world["mounts"])
            self.assertIn("LABEL=opw-data /srv/data", (self.root / "etc/fstab").read_text())
            self.assertFalse((self.root / "run/opw-volume.below").exists())

    def test_prove_names_who_still_has_it_and_keeps_fstab(self):
        web = "ab" * 32
        self.assertEqual(self.run_script().returncode, 0)
        self.world.update(claimed=9, containers={web: "app-web"})
        self.process(7, "bash", mounts=False)
        self.process(40, "ruby", container=web)
        self.process(41, "ruby", container=web)
        result = self.unmount(options=("--prove",))
        self.assertEqual(result.returncode, 1)
        self.assertIn("/srv/data was unmounted, but it is still mounted for the container app-web\n", result.stderr)
        self.assertIn("LABEL=opw-data /srv/data", (self.root / "etc/fstab").read_text())
        self.process(42, "sh", container="cd" * 32)  # one docker doesn't know
        for pid in (50, 51):
            self.process(pid, "sleep")
        self.assertIn("still mounted for sleep (process 50), sleep (process 51), the container app-web and more\n", self.unmount(options=("--prove",)).stderr)
        for pid in (40, 41, 42, 50, 51):
            (self.root / f"proc/{pid}/mountinfo").write_text("")
        self.assertIn("something still has its disk, and it couldn't be found", self.unmount(options=("--prove",)).stderr)

    def test_prove_names_who_uses_it_when_it_cant_be_unmounted(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.process(60, "postgres")
        (self.root / "proc/swaps").write_text("Filename Type Size Used Priority\n/swapfile file 1 0 -2\n/srv/data/swap file 1 0 -3\n")
        self.world.update(busy=True, users=[60], loops=["/dev/loop3 /srv/data/disk.img", "/dev/loop4 /srv/database/disk.img"])
        self.assertIn("couldn't unmount /srv/data: postgres (process 60), the swap file /srv/data/swap, the loop device /dev/loop3 on /srv/data/disk.img still uses it\n",
                      self.unmount(options=("--prove",)).stderr)
        self.world.update(users=[], loops=[])
        self.assertIn("couldn't unmount /srv/data: the swap file /srv/data/swap still uses it\n", self.unmount(options=("--prove",)).stderr)
        (self.root / "proc/swaps").unlink()
        self.assertIn("couldn't unmount /srv/data: something still uses it\n", self.unmount(options=("--prove",)).stderr)

    def test_prove_names_who_has_files_open_after_a_lazy_unmount(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.process(61, "tail", mounts=False)
        self.world.update(claimed=1, users=[61])
        self.assertIn("/srv/data was unmounted, but tail (process 61) still has files open on it\n", self.unmount(options=("--prove",)).stderr)

    # A unit with RequiresMountsFor=/srv/data, started when systemd reads fstab again, or something that took the disk then.
    def test_prove_looks_again_once_the_fstab_line_is_gone(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.world["mounts_back"] = self.world["mounts"]["/srv/data"]
        result = self.unmount(options=("--prove",))
        self.assertEqual(result.returncode, 1)
        self.assertIn("opw-data was unmounted, but it is mounted again at /srv/data", result.stderr)
        self.assertNotIn("opw-data", (self.root / "etc/fstab").read_text())
        self.assertEqual(self.run_script().returncode, 0)  # which writes it again
        self.world["mounts_back"] = None
        self.assertEqual(self.unmount(options=("--prove",)).returncode, 0)
        self.assertEqual(len([c for c in self.world["calls"] if c[0] == "python3"]), 3)  # once before systemd mounted it, then twice

    def test_prove_says_what_it_cant_tell(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.world["cant_open"] = "Permission denied"
        result = self.unmount(options=("--prove",))
        self.assertIn("/srv/data was unmounted, but whether anything still has it couldn't be told: Permission denied\n", result.stderr)
        self.assertEqual(self.run_script().returncode, 0)
        (self.bin / "python3").unlink()
        real = os.environ["PATH"]
        tools = self.dir / "tools"
        tools.mkdir()
        for tool in ("sh", "mkdir", "flock", "readlink", "grep", "env", "ls", "rmdir", "sort", "tr"):
            (tools / tool).symlink_to(subprocess.run(["which", tool], capture_output=True, text=True, check=True).stdout.strip())
        os.environ["PATH"] = str(tools)
        self.addCleanup(os.environ.__setitem__, "PATH", real)
        result = self.unmount(options=("--prove",))
        self.assertEqual(result.returncode, 1)
        self.assertIn("python3 isn't installed, and without it whether anything still has /srv/data can't be told: left alone", result.stderr)
        self.assertIn("/srv/data", self.world["mounts"])

    def test_prove_refuses_a_volume_whose_disk_isnt_there(self):
        self.found("sdb")["label"] = ""
        self.assertEqual(self.unmount().returncode, 0)
        result = self.unmount(options=("--prove",))
        self.assertEqual(result.returncode, 1)
        self.assertIn("no disk has the label opw-data, so whether anything uses it can't be told", result.stderr)

    def test_again_takes_a_volume_that_isnt_mounted_and_still_checks_one_that_is(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.unmount(folders=("docker",), options=("--prove",)).returncode, 0)
        self.assertIn("can't check its data", self.unmount(folders=("docker",), options=("--prove",)).stderr)
        self.assertEqual(self.unmount(folders=("docker",), options=("--prove", "--again")).returncode, 0)
        self.assertEqual(self.run_script().returncode, 0)
        (self.root / "srv/data/docker").mkdir()
        (self.root / "srv/data/docker/overlay2").write_text("")
        self.assertIn("holds a service's data", self.unmount(folders=("docker",), options=("--prove", "--again")).stderr)

    def test_a_folder_it_cant_open_again_stops_no_mount(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.world.update(closed=True, chattr_fails=True)
        result = self.run_script()
        self.assertEqual(result.returncode, 0)
        self.assertIn("couldn't open /srv/data on the system disk again; the volume is mounted all the same", result.stderr)
        self.world["bind_fails"] = True
        self.assertEqual(self.run_script().returncode, 0)
        (self.root / "run/opw-volume.below").write_text("")  # nor when it can't even make the folder to look through
        self.assertEqual(self.run_script().returncode, 0)


if __name__ == "__main__":
    unittest.main()
