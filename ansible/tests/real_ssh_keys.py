"""Keys put on an instance that exists (SSH-KEYS), for real: ssh_keys.yml over SSH, as the console's worker runs it, against
OpenSSH and systemd. What was changed stays only when the worker signs in anew; otherwise it goes after 2 minutes, or at the next
start.

In a container of its own with systemd, thrown away after. CI runs it for each distribution an instance can have (Infra CI,
"First check"); the name keeps it out of unittest's discovery. It needs Docker, Ansible and OpenSSH's client:

    python3 ansible/tests/real_ssh_keys.py debian:13"""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ANSIBLE = Path(__file__).resolve().parent.parent
HOST = "ssh-keys"
DOCKERFILE = """FROM mirror.gcr.io/library/{image}
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends dbus openssh-server python3 sudo systemd systemd-sysv > /dev/null
RUN useradd --create-home --shell /bin/bash engineer && echo 'engineer ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/engineer && chmod 0440 /etc/sudoers.d/engineer
RUN systemctl enable ssh
CMD ["/lib/systemd/systemd"]
"""
FILE = "/home/engineer/.ssh/authorized_keys"
fine = []


def sh(*argv, **kwargs):
    return subprocess.run(argv, check=True, capture_output=True, text=True, **kwargs).stdout.strip()


def expect(said, holds, log=""):
    print(f"{'ok  ' if holds else 'FAIL'} {said}", flush=True)
    if not holds:
        print(log)
    fine.append(holds)


class Instance:
    def __init__(self, name, folder):
        self.name, self.folder, self.inventory = name, folder, folder / "inventory.py"
        self.key = {}
        for who in ("console", "laptop", "friend"):
            sh("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", who, "-f", str(folder / who))
            self.key[who] = (folder / f"{who}.pub").read_text().strip()
        self.inventory.write_text(f"#!/usr/bin/env python3\nprint({json.dumps({'all': {'hosts': [HOST]}, '_meta': {'hostvars': {HOST: {}}}})!r})\n")
        self.inventory.chmod(0o755)

    def root(self, *argv, **kwargs):
        return sh("docker", "exec", self.name, *argv, **kwargs)

    def ready(self):
        """Its port, which a restart changes, once sshd answers."""
        self.port = sh("docker", "port", self.name, "22/tcp").splitlines()[0].rsplit(":", 1)[1]
        for _ in range(60):
            if subprocess.run(["ssh-keyscan", "-p", self.port, "127.0.0.1"], capture_output=True, text=True, check=False).stdout:
                return
            time.sleep(1)
        raise SystemExit("sshd never answered")

    def options(self, fresh=False):
        shared = ["-o", f"UserKnownHostsFile={self.folder}/known_hosts", "-o", "StrictHostKeyChecking=no", "-o", "IdentitiesOnly=yes"]
        if fresh: # as Runs::AnsibleWork#ssh_args has it
            return [*shared, "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "IdentityAgent=none"]
        return [*shared, "-o", "ControlMaster=auto", "-o", "ControlPersist=60s", "-o", f"ControlPath={self.folder}/cm-%C"]

    def play(self, fresh=False, **variables):
        """ssh_keys.yml, as the console's key: its log, and what it reported or None."""
        given = {"ansible_host": "127.0.0.1", "ansible_port": int(self.port), "ansible_user": "engineer", "ansible_ssh_private_key_file": str(self.folder / "console"),
                 "ansible_ssh_args": " ".join(self.options(fresh)), "ssh_keys_user": "engineer", **variables}
        done = subprocess.run(["ansible-playbook", "ssh_keys.yml", "--limit", HOST, "--inventory", str(self.inventory), "--extra-vars", json.dumps(given)],
                              cwd=ANSIBLE, env={**os.environ, "ANSIBLE_CALLBACK_RESULT_FORMAT": "json"}, capture_output=True, text=True, check=False)
        log = done.stdout + done.stderr
        parts = [json.loads(json.loads(f'"{said}"')) for said in re.findall(r'"msg": "OP_WORKS_SSH_KEYS (.*)"$', log, re.M)]
        whole = parts and done.returncode == 0 and len(parts) == parts[0]["parts"]
        return log, {**parts[0], "keys": [key for part in parts for key in part["keys"]]} if whole else None

    def signs_in(self, who):
        return subprocess.run(["ssh", *self.options(fresh=True), "-o", "BatchMode=yes", "-i", str(self.folder / who), "-p", self.port, "engineer@127.0.0.1", "true"],
                              capture_output=True, check=False).returncode == 0

    def lines(self):
        return self.root("cat", FILE).splitlines()

    def waits(self):
        return self.root("sh", "-c", "ls /var/lib/op-works/ssh-keys").split().count("pending.json") == 1


def check(image):
    tag = f"ssh-keys-{image.replace(':', '-')}"
    subprocess.run(["docker", "build", "--quiet", "--tag", tag, "-"], input=DOCKERFILE.format(image=image), text=True, check=True)
    name = sh("docker", "run", "--detach", "--privileged", "--cgroupns", "private", "--tmpfs", "/run", "--publish", "127.0.0.1::22", tag)
    try:
        with tempfile.TemporaryDirectory() as folder:
            one = Instance(name, Path(folder))
            by_hand = ["# added by hand", one.key["friend"], one.key["console"]]
            one.root("install", "-d", "-m", "0700", "-o", "engineer", "-g", "engineer", "/home/engineer/.ssh")
            sh("docker", "exec", "--interactive", "--user", "engineer", name, "sh", "-c", f"umask 077; cat > {FILE}", input="".join(f"{line}\n" for line in by_hand))
            one.ready()
            wanted = [one.key["console"], one.key["laptop"]]

            log, read = one.play(ssh_keys_only_read=True)
            expect("Its keys are read, and nothing is left there", read is not None and not read["changed"] and len(read["keys"]) == 2
                   and one.root("sh", "-c", "ls -d /var/lib/op-works/ssh-keys /usr/local/lib/op-works 2>/dev/null || true") == "" and one.lines() == by_hand, log)
            log, said = one.play(ssh_keys_wanted=wanted)
            expect("The laptop's key is put beside those that were there", said is not None and said["changed"] and one.lines() == [*by_hand, one.key["laptop"]] and one.waits(), log)
            expect("Every key lets its owner in", all(one.signs_in(who) for who in one.key))
            log, kept = one.play(fresh=True, ssh_keys_keep=said["token"])
            expect("It is kept once the worker signs in anew", kept is not None and not one.waits() and len(kept["keys"]) == 3, log)
            log, again = one.play(ssh_keys_wanted=wanted)
            expect("Again changes nothing", again is not None and not again["changed"] and not one.waits(), log)

            gone = next(key["fingerprint"] for key in again["keys"] if key["comment"] == "laptop")
            log, said = one.play(ssh_keys_wanted=[one.key["console"]], ssh_keys_removed=[gone])
            log, kept = one.play(fresh=True, ssh_keys_keep=said["token"]) if said else (log, None)
            expect("A key is taken off, and no longer lets its owner in", kept is not None and one.lines() == by_hand and not one.signs_in("laptop") and one.signs_in("friend"), log)

            print("     (2 minutes)", flush=True)
            one.root("sh", "-c", f"sed -i '/ laptop$/d' {FILE}")
            log, said = one.play(ssh_keys_wanted=wanted)
            time.sleep(130)
            expect("What nobody kept is undone after 2 minutes", said is not None and one.lines() == by_hand and not one.waits(), log)
            log, late = one.play(fresh=True, ssh_keys_keep=said["token"])
            expect("It can't be kept after that", late is None and "undone already" in log, log)

            log, said = one.play(ssh_keys_wanted=wanted)
            there = one.lines()
            sh("docker", "restart", "--time", "1", name) # as a power cut: nothing stops the undo first
            one.ready()
            for _ in range(30):
                if not one.waits():
                    break
                time.sleep(1)
            expect("What nobody kept is undone at the next start", said is not None and one.key["laptop"] in there and one.lines() == by_hand and not one.waits(), log)
            expect("Nothing of it is left to run", one.root("sh", "-c", "systemctl is-enabled opw-ssh-keys-undo.service || true") == "disabled")

            # Why the second half has a connection of its own: the first one stays open for a minute, whatever the file says.
            one.play(ssh_keys_wanted=[one.key["console"]])
            one.root("sh", "-c", f"sed -i '/ console$/d' {FILE}")
            open_one, _ = one.play(ssh_keys_keep="x")
            fresh, _ = one.play(fresh=True, ssh_keys_keep="x")
            expect("An open connection says nothing of a key that is gone; a new one does", "undone already" in open_one and "UNREACHABLE" in fresh, open_one + fresh)
    finally:
        subprocess.run(["docker", "rm", "--force", "--volumes", name], check=True, capture_output=True)


if __name__ == "__main__":
    for given in sys.argv[1:]:
        check(given)
    sys.exit(0 if all(fine) else 1)
