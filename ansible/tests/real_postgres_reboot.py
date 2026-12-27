"""A move of PostgreSQL's data cut off by a real restart (MOUNT-MOVE): in a VM, which loses its power, or is told to restart, in
the middle of the switch, and must come back with PostgreSQL in the place that the move's rule says. CI runs it (Infra CI,
"PostgreSQL's move cut off by a restart") on a runner with KVM; the name keeps it out of unittest's discovery.

    python3 ansible/tests/real_postgres_reboot.py <a Debian cloud image, qcow2>

The VM runs this file too, for each part, with real_postgres_move.py's PostgreSQL, app and pgBackRest."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from real_postgres_move import BOOT, PLACED, STATE, SYSTEM, UNIT, RealMoveTest, root, there

HERE = Path(__file__).resolve()
JOURNAL = f"{STATE}/journal.json"
RUNNING = "[ \"$(docker inspect --format '{{.State.Running}}' postgres)\" = true ]"
# The script went on from there, which it does only once the disk has what the journal says.
UNHELD = "[ \"$(docker inspect --format '{{.HostConfig.RestartPolicy.Name}}' postgres)\" = unless-stopped ]"
POWER = "echo b > /proc/sysrq-trigger"  # restarts at once: nothing is stopped, written out or unmounted
# The script is held where it is until systemd ends it for the restart: it would be done by then otherwise.
ORDERLY = f"systemctl kill --signal=STOP {UNIT}.service; systemctl reboot"
# The script as it is, but that the disk takes three seconds to have the journal once it says accepted. Until then a power
# cut undoes that, and the move goes back, as it should: nothing was written yet. Usually that lasts for some milliseconds.
SLOW = "/usr/local/sbin/opw-postgres-move-slow"
SYNC = "    def sync(self, path):\n"
WAITS = f"""        if path == FOLDER and '"accepted"' in (read("{JOURNAL}") or ""):
            time.sleep(3)
"""
# What to wait for, how it restarts, and where the data must be after it. The last one has moved, so it is the last.
LATE = "PostgreSQL runs from the new place, whose disk then comes back late"
ACCEPTED = "the new place is accepted"
CUTS = {
    "the copy is tried": (f"grep -q stopping {JOURNAL} && docker ps --quiet --filter name=opw-postgres-move-trial | grep -q .", POWER, SYSTEM),
    "the old folder has its new name": ("[ -d {old} ]", POWER, SYSTEM),
    "PostgreSQL runs from the new place": (f"grep -q switching {JOURNAL} && {RUNNING}", POWER, SYSTEM),
    "PostgreSQL runs from the new place, told to restart": (f"grep -q switching {JOURNAL} && {RUNNING}", ORDERLY, SYSTEM),
    LATE: (f"grep -q switching {JOURNAL} && {RUNNING}", POWER, SYSTEM),
    ACCEPTED: (f"grep -q accepted {JOURNAL} && {UNHELD}", POWER, PLACED),
}


# In the VM ---------------------------------------------------------------------------------------------------------------


def test():
    RealMoveTest.dir = Path(tempfile.mkdtemp())
    return RealMoveTest()


def prepare():
    RealMoveTest.device = "/dev/vdb"
    test()
    RealMoveTest.prepare()


def slowed():
    text = root("cat", "/usr/local/sbin/opw-postgres-move").stdout
    if text.count(SYNC) != 1:
        raise AssertionError("the script has no sync() to slow down")
    root("tee", SLOW, input=text.replace(SYNC, SYNC + WAITS))
    root("chmod", "0700", SLOW)


def cut(number, name):
    seen, restart, _ = CUTS[name]
    seen = seen.replace("{old}", f"{SYSTEM}.moved-{number}")
    test().start(int(number), **({"runs": SLOW, "ready": slowed} if name == ACCEPTED else {}))
    if name == LATE:
        root("sed", "-i", "s/^LABEL=opw-movetest /#&/", "/etc/fstab")
    # Ends without a restart, which the host sees, if the move ended first.
    root("sh", "-c", f"until {seen}; do [ -e {JOURNAL} ] || exit 3; sleep 0.01; done; {restart}; sleep 600", stderr=None, check=False)


def without():
    """The boot without the volume: PostgreSQL and its app run from the old place, and the move isn't ended."""
    one = test()
    for _ in range(90):
        if '"back"' in root("cat", JOURNAL).stdout:
            break
        time.sleep(2)
    one.assertEqual((one.where(), one.up("postgres"), one.up("web")), (SYSTEM, "true unless-stopped", "true always"))
    one.rows()
    one.assertEqual(root("ls", "-A", "/srv/movetest").stdout, "", "it wrote under the volume's mount point")
    time.sleep(35)  # it has tried again, and still waits
    one.assertTrue(there(JOURNAL))
    root("sed", "-i", "s/^#LABEL=opw-movetest /LABEL=opw-movetest /", "/etc/fstab")
    root("systemctl", "daemon-reload")
    root("mount", "/srv/movetest")


def after(where):
    for _ in range(300):
        if not there(JOURNAL) and not there(f"/etc/systemd/system/{BOOT}"):
            break
        time.sleep(2)
    one = test()
    one.settled(where)
    changed = one.role("movetest" if where == PLACED else "")
    one.assertEqual(changed, [], "the role finds nothing left to change")
    one.archived()


def home(number):
    one = test()
    one.step("discard", number=int(number))
    one.step("copy", "", number=int(number) + 500)
    one.step("move", "", number=int(number) + 500)
    one.step("discard", "", number=int(number) + 500)


# On the runner -----------------------------------------------------------------------------------------------------------


class Vm:
    def __init__(self, image):
        self.dir = Path(tempfile.mkdtemp())
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", self.dir / "key"], check=True)
        user = {"name": "engineer", "shell": "/bin/bash", "sudo": "ALL=(ALL) NOPASSWD:ALL", "ssh_authorized_keys": [(self.dir / "key.pub").read_text().strip()]}
        (self.dir / "user-data").write_text("#cloud-config\n" + json.dumps({"users": [user], "package_update": True, "packages": ["git", "python3-venv", "python3-requests", "rsync"]}))
        subprocess.run(["cloud-localds", self.dir / "seed.iso", self.dir / "user-data"], check=True)
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-F", "qcow2", "-b", Path(image).resolve(), self.dir / "system.qcow2", "20G"], check=True)
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", self.dir / "volume.qcow2", "4G"], check=True)
        self.process = subprocess.Popen(["sudo", "qemu-system-x86_64", "-machine", "q35,accel=kvm", "-cpu", "host", "-smp", "4", "-m", "6G", "-display", "none",
                                         "-serial", f"file:{self.dir}/console.log", "-drive", f"file={self.dir}/system.qcow2,if=virtio", "-drive", f"file={self.dir}/volume.qcow2,if=virtio",
                                         "-cdrom", self.dir / "seed.iso", "-nic", "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22"])

    def ssh(self, command, check=True, timeout=1500, **kwargs):
        argv = ["ssh", "-q", "-i", self.dir / "key", "-p", "2222", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "ConnectTimeout=5",
                "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2", "engineer@127.0.0.1", command]
        return subprocess.run(argv, check=check, timeout=timeout, **kwargs)

    def boot(self):
        try:
            return self.ssh("cat /proc/sys/kernel/random/boot_id", check=False, timeout=30, capture_output=True, text=True).stdout.strip()
        except subprocess.TimeoutExpired:
            return ""

    def started(self, last=""):
        """Waits for a boot that isn't the last one."""
        for _ in range(300):
            now = self.boot()
            if now and now != last:
                return now
            time.sleep(2)
        raise AssertionError("the VM didn't start again")

    def part(self, *argv, check=True):
        return self.ssh(f"PATH=$HOME/venv/bin:$PATH python3 ansible/tests/real_postgres_reboot.py {' '.join(json.dumps(str(a)) for a in argv)}", check=check)


def main(image):
    vm = Vm(image)
    try:
        boot = vm.started()
        vm.ssh("cloud-init status --wait > /dev/null || cloud-init status --long")
        packed = subprocess.run(["tar", "--create", "--gzip", "--directory", HERE.parents[2], "ansible"], check=True, capture_output=True).stdout
        vm.ssh("tar --extract --gzip", input=packed)
        play = json.dumps([{"hosts": "all", "roles": ["docker"]}])
        # The worker's collection, from its repository rather than Galaxy (infra-ci.yml).
        commit = re.search(r"^ARG COMMUNITY_DOCKER_COMMIT=([0-9a-f]{40})$", (HERE.parents[2] / "console/Dockerfile").read_text(), re.M)[1]
        vm.ssh(f"""set -e; python3 -m venv venv; . venv/bin/activate; pip install --quiet ansible-core=={os.environ['ANSIBLE_CORE_VERSION']}
                   ansible-galaxy collection install --no-deps git+https://github.com/ansible-collections/community.docker.git,{commit} > /dev/null; echo '{play}' > docker.json
                   ANSIBLE_ROLES_PATH=ansible/roles ansible-playbook -i here, -c local -e ansible_python_interpreter=/usr/bin/python3 docker.json; sudo usermod --append --groups docker engineer""")
        vm.ssh("docker pull --quiet mirror.gcr.io/library/postgres:17 && docker tag mirror.gcr.io/library/postgres:17 postgres:17")
        vm.part("prepare")
        number = 200
        for turn in range(int(os.environ["TURNS"])):
            for name in (LATE, ACCEPTED):
                number += 1
                where = CUTS[name][2]
                vm.ssh("echo BEFORE; grep -n movetest /etc/fstab; date +%s.%N", check=False)
                ended = vm.part("cut", number, name, check=False)
                if ended.returncode != 255:
                    raise AssertionError(f"it wasn't cut off when {name}: {ended.returncode}")
                boot = vm.started(boot)
                time.sleep(20)
                print(f"== turn {turn}, {name}", flush=True)
                vm.ssh("grep -n movetest /etc/fstab; findmnt /srv/movetest; ls /etc/systemd/system/docker.service.d; systemctl is-active srv-movetest.mount", check=False)
                if name == ACCEPTED and vm.ssh("findmnt /srv/movetest > /dev/null", check=False).returncode:
                    print("NOT MOUNTED", flush=True)
                    vm.ssh("ls -l --time-style=full-iso /etc/fstab; cat /etc/fstab; sudo systemctl status --no-pager --full srv-movetest.mount 'systemd-fsck@*' 'dev-disk-by*movetest.device'; ls -l /dev/disk/by-label; sudo blkid; "
                           "sudo journalctl --no-pager -b -u srv-movetest.mount -u 'systemd-fsck@*'; sudo journalctl --no-pager -b -k | grep -i 'ext4\\|vdb\\|vda'; sudo journalctl --no-pager -b | grep -i 'movetest\\|fstab\\|cloud-init' | head -60; sudo journalctl --no-pager -b -1 | tail -40", check=False)
                    raise AssertionError("not mounted")
                if name == LATE:
                    vm.part("without")
                vm.part("after", where)
            vm.part("home", number)
    except BaseException:
        subprocess.run(["sudo", "tail", "--lines", "60", vm.dir / "console.log"], check=False)
        if vm.boot():
            vm.ssh(f"sudo journalctl --no-pager --lines 150 --unit opw-postgres-move --unit {BOOT} --unit docker; sudo cat {JOURNAL}; docker ps --all; sudo ls -l /opt/postgres /srv/movetest/postgresql", check=False)
        raise
    finally:
        subprocess.run(["sudo", "kill", str(vm.process.pid)], check=False)


if __name__ == "__main__":
    parts = {"prepare": prepare, "cut": cut, "after": after, "without": without, "home": home, "replayed": lambda: test().replayed()}
    parts.get(sys.argv[1], main)(*sys.argv[2 if sys.argv[1] in parts else 1:])
