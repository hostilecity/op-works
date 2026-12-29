"""A service's first check (FR-4.2), as the console's worker makes it before anyone approves it: playbook.yml --check on an
instance that never had the service must finish, and say what an apply would change. Then with Docker applied for real, each
service that isn't there yet again, and Docker itself: unchanged, changed by hand, and broken, which must fail.

In a container of its own with systemd, thrown away after. CI runs it (Infra CI, "First check"), for each distribution an
instance can have; the name keeps it out of unittest's discovery. It needs Docker, Ansible and the pinned collection:

    python3 ansible/tests/real_first_check.py debian:13"""
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

ANSIBLE = Path(__file__).resolve().parent.parent
PLATFORMS = {"debian:13": "debian13", "ubuntu:26.04": "ubuntu2604"}
HOST = "first-check"
# What the image has of what the roles and Ansible use (images/scripts/base.sh and the hardening role; python3-requests comes with
# cloud-init). Not python3-debian, which no list of the image's names. Without package lists, as the image ships.
DOCKERFILE = """FROM mirror.gcr.io/library/{image}
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends ca-certificates curl dbus gnupg minisign openssl procps python3 python3-apt python3-requests sudo systemd systemd-sysv tzdata > /dev/null && rm -rf /var/lib/apt/lists/*
RUN useradd --create-home --shell /bin/bash engineer && echo 'engineer ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/engineer && chmod 0440 /etc/sudoers.d/engineer
CMD ["/lib/systemd/systemd"]
"""
# Made up, each in the form that its role takes.
SECRETS = {"OP_WORKS_BACKUP_BUCKET": "example-backups", "OP_WORKS_AGE_RECIPIENT": "age1" + "q" * 58, "OP_WORKS_BACKUP_WRITER_KEY": "{}",
           "OP_WORKS_BACKUP_PGBACKREST_KEY": "{}", "OP_WORKS_PGBACKREST_PASSPHRASE": "only-for-this-test-" + "x" * 32}
POSTGRES = {"postgres_app_user": "app", "postgres_app_databases": ["app"], "postgres_app_password": "only-for-this-test",
            "postgres_kamal_network": "kamal", "postgres_kamal_subnet": "172.30.0.0/16"}
BACKUPS = {**POSTGRES, "backup_agent_databases": ["app"], "backup_agent_at": "03:00"}
RUNNER = {"github_runner_target": "org:example-org", "github_runner_runners": 2, "github_runner_labels": ["deploy"]}
TUNNEL = {"cloudflare_tunnel_tunnel_name": "example", "cloudflare_tunnel_routes": [{"hostname": "app.example.net", "vm": "web", "port": 80, "scheme": "http", "origin": "web-vm.example.net"}]}
# The services on the instance, their inputs, and what the check must say of what it can't look at yet.
NEW = [
    (["docker"], {}, ["Docker's repository would be added", "Docker Engine would be installed", "engineer would be added to the docker group"]),
    (["docker", "postgres"], {**POSTGRES, "postgres_used_by": "other_instances"}, ["The Docker network kamal would be created", "PostgreSQL would be deployed", "Would create the user app", "Would create app"]),
    (["docker", "postgres", "backup_agent"], {**BACKUPS, "backup_agent_method": "pg_dump", "backup_agent_interval": "daily"}, ["The op-works-backup timer would be"]),
    (["docker", "postgres", "backup_agent"], {**BACKUPS, "backup_agent_method": "pgbackrest"}, ["pgbackrest:17 would be built", "postgres would be redeployed", "stanza would be created"]),
    (["github_runner"], RUNNER, ["web-1 would be registered", "web-2 would be registered"]),
    (["docker", "github_runner"], RUNNER, ["runner would be added to the docker group", "web-1 would be registered"]),
    (["cloudflare_tunnel"], TUNNEL, ["Cloudflare's apt repository would be added", "would be installed, and held", "cloudflared started"]),
    (["docker", "cloudflare_tunnel"], TUNNEL, ["Docker Engine would be installed", "cloudflared started"]),
    (["fleet_agent"], {"fleet_agent_version": "0.2.0"}, ["The fleet agent would be installed"]),
    (["docker", "fleet_agent"], {"fleet_agent_version": "0.2.0"}, ["Docker Engine would be installed", "The fleet agent would be installed"]),
    (["docker", "plausible"], {"plausible_hostname": "stats.example.net"}, ["Docker Engine would be installed"]),
]
RECAP = re.compile(rf"^{HOST}\s+: ok=\d+\s+changed=(\d+)\s+unreachable=(\d+)\s+failed=(\d+)", re.M)


def sh(*argv, **kwargs):
    return subprocess.run(argv, check=True, capture_output=True, text=True, **kwargs).stdout.strip()


def available(role, platform):
    """Whether the console offers the role on the platform (UBI-ROLES): Debian's alone where its catalog entry names none."""
    return platform in (yaml.safe_load((ANSIBLE / "roles" / role / "meta/console.yml").read_text()).get("platforms") or ["debian13"])


class Instance:
    def __init__(self, name, folder):
        self.name, self.inventory = name, folder / "inventory.py"

    def play(self, services, inputs, *options):
        """playbook.yml on the instance with these services: its log, and its recap's (changed, unreachable, failed)."""
        listing = {**{service: {"hosts": [HOST]} for service in services},
                   "_meta": {"hostvars": {HOST: {"instance_name": "web", "instance_volumes": [], **inputs}}}}
        self.inventory.write_text(f"#!/usr/bin/env python3\nprint({json.dumps(listing)!r})\n")  # ansible.cfg takes scripts only
        self.inventory.chmod(0o755)
        connection = {"ansible_connection": "community.docker.docker", "ansible_host": self.name, "ansible_user": "engineer"}
        done = subprocess.run(["ansible-playbook", "playbook.yml", "--inventory", str(self.inventory), "--extra-vars", json.dumps(connection), *options],
                              cwd=ANSIBLE, env={**os.environ, **SECRETS}, capture_output=True, text=True, check=False)
        log = done.stdout + done.stderr
        recap = RECAP.search(log)
        return log, tuple(map(int, recap.groups())) if recap else None

    def root(self, *argv):
        return sh("docker", "exec", self.name, *argv)


def expect(said, holds, log):
    print(f"{'ok  ' if holds else 'FAIL'} {said}", flush=True)
    if not holds:
        print(log)
    return holds


def finishes(instance, when, services, inputs, reports=()):
    log, recap = instance.play(services, inputs, "--check")
    missing = [words for words in reports if words not in log]
    # An error that the role ignores is as red in the console's log as one that stops it.
    fine = recap is not None and recap[0] > 0 and recap[1:] == (0, 0) and "fatal:" not in log and not missing
    return expect(f"{when}, {' + '.join([*services, inputs.get('backup_agent_method', '')]).removesuffix(' + ')}: {recap}{f', without {missing}' if missing else ''}", fine, log)


def unreached(instance):
    """The package lists alone, last, as the instance's network is gone after: with names that are found and no route to them."""
    sh("docker", "network", "disconnect", "bridge", instance.name)
    mirrors = ["deb.debian.org", "security.debian.org", "archive.ubuntu.com", "security.ubuntu.com"]
    instance.root("sh", "-c", f"echo '192.0.2.7 {' '.join(mirrors)} download.docker.com' >> /etc/hosts")
    alone = (["docker"], {}, "--check", "--tags", "package_lists")
    log, recap = instance.play(*alone)
    yield expect(f"Without a route, lists that were read are left alone: {recap}", recap == (0, 0, 0), log)
    for when, gone in [("one suite of them was never read", "*security*Release"), ("none was", "*")]:
        instance.root("sh", "-c", f"rm -rf /var/lib/apt/lists/{gone}")
        log, recap = instance.play(*alone)
        why = re.search(rf"Failed to fetch https?://(?:{'|'.join(map(re.escape, mirrors))})/\S* [^\n]*?Network is unreachable", log)
        yield expect(f"Without a route it fails and names the mirror, where {when}: {recap}", recap is not None and recap[2] == 1 and why is not None, log)


def check(image):
    fine, platform = [], PLATFORMS[image]
    tag = f"first-check-{platform}"
    subprocess.run(["docker", "build", "--quiet", "--tag", tag, "-"], input=DOCKERFILE.format(image=image), text=True, check=True)
    # Its Docker's data on volumes of the container's own: overlay doesn't go on overlay.
    name = sh("docker", "run", "--detach", "--rm", "--privileged", "--cgroupns", "private", "--tmpfs", "/run", "--volume", "/var/lib/docker", "--volume", "/var/lib/containerd", tag)
    try:
        with tempfile.TemporaryDirectory() as folder:
            instance = Instance(name, Path(folder))
            subprocess.run(["docker", "exec", name, "sh", "-c", "for n in $(seq 60); do systemctl is-system-running 2> /dev/null | grep -qE 'running|degraded' && exit; sleep 1; done; exit 1"], check=True)
            new = [case for case in NEW if all(available(role, platform) for role in case[0])]
            for services, inputs, reports in new:
                instance.root("sh", "-c", "rm -rf /var/lib/apt/lists/*")  # each is the first
                fine.append(finishes(instance, "On a new instance", services, inputs, reports))

            if available("github_runner", platform):
                unit = "/etc/systemd/system/actions.runner.web-1.service"
                instance.root("sh", "-c", f"printf '[Service]\\nExecStart=/bin/true\\n' > {unit} && systemctl daemon-reload")
                log, recap = instance.play(["github_runner"], RUNNER, "--check")
                shown = re.findall(r"^TASK \[github_runner : Start the runner\] \**\n(\w+): ", log, re.M)
                fine.append(expect(f"A stopped runner shows as drift, one not there yet is skipped: {recap}, {shown}", recap is not None and recap[1:] == (0, 0) and shown == ["changed", "skipping"], log))
                instance.root("sh", "-c", f"rm {unit} && systemctl daemon-reload")

            log, recap = instance.play(["docker"], {})
            fine.append(expect(f"Docker applied: {recap}", recap is not None and recap[1:] == (0, 0) and instance.root("systemctl", "is-active", "docker") == "active", log))
            instance.root("test", "-f", "/usr/lib/python3/dist-packages/debian/deb822.py")  # where cloudflare_tunnel looks for it
            log, recap = instance.play(["docker"], {}, "--check")
            fine.append(expect(f"Docker checked again: {recap}", recap == (0, 0, 0), log))
            for services, inputs, _ in new:
                if len(services) > 1:
                    fine.append(finishes(instance, "With Docker there", services, inputs))

            instance.root("gpasswd", "--delete", "engineer", "docker")
            log, recap = instance.play(["docker"], {}, "--check")
            fine.append(expect(f"Docker with its user out of the group: {recap}", recap == (1, 0, 0), log))
            instance.root("sh", "-c", "echo '{' > /etc/docker/daemon.json")
            log, recap = instance.play(["docker"], {}, "--check")
            fine.append(expect(f"Docker with settings that can't be read fails: {recap}", recap is not None and recap[2] == 1 and "isn't valid JSON" in log, log))
            fine += unreached(instance)
    finally:
        subprocess.run(["docker", "rm", "--force", "--volumes", name], check=True, capture_output=True)
    return all(fine)


if __name__ == "__main__":
    sys.exit(0 if all([check(image) for image in sys.argv[1:]]) else 1)
