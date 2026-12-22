#!/usr/bin/env python3
"""Restart Docker and a VM's long-lived containers, then check their resolvers (MOVE-RESTARTS-SERVICES, FR-6.7).

Run as root by services_restart.yml, once no runner job runs:

    services_restart.py <name>

<name> is the name each container looks up with getent where its image has getent: the VM's own DNS name, which
OPNsense's Unbound answers through the tenant's DNS rule, so the check needs no egress.

1. Lists the long-lived containers: running ones with a restart policy of always or unless-stopped, or Kamal's labels
   (service, and role for an app), never one started with --rm. Those an earlier run stopped and didn't start again
   (it stopped part way, or a start failed) are kept in STATE and added, so a Retry starts them. When dockerd is down,
   nothing is listed or stopped: it is restarted first, and the list is taken once it runs.
2. Stops them in reverse order: kamal-proxy, then the apps, then their dependencies.
3. Restarts docker.service and waits until systemd says it's active and docker info answers. If it doesn't within
   DOCKER_WAIT seconds, it starts no container and reports the service's state and its last journal lines.
4. Starts them in order: dependencies (postgres and other accessories) first, then the apps, kamal-proxy last. One
   with restart policy always is already back with the daemon: it's restarted again in its place.
5. Checks each: its resolv.conf's upstream resolvers (the "# ExtServers:" line behind Docker's embedded 127.0.0.11)
   must be the host's nameservers, never loopback or none; and, where the image has getent, that it resolves <name>.

Prints one JSON object on stdout, which the play hands back to the worker.
"""
import ipaddress
import json
import os
import re
import subprocess
import sys
import time

STATE = "/var/lib/op-works/services-restart.json"
LONG_LIVED_POLICIES = ("always", "unless-stopped")
DOCKER_WAIT = 120
STOP_SECONDS = 10
JOURNAL_LINES = 20
# docker exec's exit status when the command isn't in the image (127) or can't be run (126).
NO_COMMAND = (126, 127)


def sh(argv, timeout=120):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, check=False)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(argv, 124, "", "timed out")


def long_lived(container):
    """Whether a container's inspect output is a long-lived one the restart takes."""
    host = container.get("HostConfig") or {}
    if host.get("AutoRemove"):
        return False
    labels = (container.get("Config") or {}).get("Labels") or {}
    policy = (host.get("RestartPolicy") or {}).get("Name") or ""
    return policy in LONG_LIVED_POLICIES or "service" in labels


def name_of(container):
    return (container.get("Name") or "").lstrip("/")


def tier(container):
    """0: dependencies (accessories and other services), 1: Kamal app containers, and a Compose service that depends on
    others (Plausible on its databases), 2: kamal-proxy."""
    image = ((container.get("Config") or {}).get("Image") or "").split("@")[0].rsplit(":", 1)[0]
    if name_of(container) == "kamal-proxy" or image.endswith("/kamal-proxy") or image == "kamal-proxy":
        return 2
    labels = (container.get("Config") or {}).get("Labels") or {}
    if ("service" in labels and "role" in labels) or labels.get("com.docker.compose.depends_on"):
        return 1
    return 0


def ordered(containers):
    return sorted(containers, key=lambda c: (tier(c), name_of(c)))


def _addresses(words):
    found = []
    for word in words:
        word = word.strip()
        match = re.fullmatch(r"host\((.*)\)", word)
        try:
            found.append(str(ipaddress.ip_address(match.group(1) if match else word)))
        except ValueError:
            continue
    return found


def nameservers(text):
    """The nameserver lines of a resolv.conf, in order."""
    return _addresses(line.split()[1] for line in text.splitlines() if line.startswith("nameserver") and len(line.split()) > 1)


def upstreams(text):
    """Where a container's lookups go: behind Docker's embedded resolver (127.0.0.11), its "# ExtServers:" line;
    otherwise the nameservers resolv.conf names."""
    listed = nameservers(text)
    if listed == ["127.0.0.11"]:
        match = re.search(r"^# ExtServers: \[(.*)\]\s*$", text, re.M)
        return _addresses(match.group(1).split()) if match else []
    return listed


def resolver_problem(container_text, host_text):
    """Why a container's upstream resolvers aren't the host's, or None."""
    found = upstreams(container_text)
    host = [a for a in nameservers(host_text) if not ipaddress.ip_address(a).is_loopback]
    if not found:
        return "its resolv.conf names no upstream resolver"
    loopback = [a for a in found if ipaddress.ip_address(a).is_loopback]
    if loopback:
        return "its upstream resolvers are loopback (" + ", ".join(loopback) + "), which answer nothing"
    others = [a for a in found if a not in host]
    if others:
        return "its upstream resolvers (" + ", ".join(found) + ") aren't the host's (" + (", ".join(host) or "none") + ")"
    return None


def inspect(ids):
    if not ids:
        return []
    out = sh(["docker", "inspect", *ids])
    if out.returncode != 0:
        # One of them is gone: inspect each alone and keep those still there.
        return [c for i in ids for c in inspect_one(i)]
    return json.loads(out.stdout)


def inspect_one(ident):
    out = sh(["docker", "inspect", ident])
    return json.loads(out.stdout) if out.returncode == 0 else []


def load_state():
    try:
        with open(STATE, encoding="utf-8") as handle:
            names = json.load(handle)
        return [n for n in names if isinstance(n, str)]
    except (OSError, ValueError):
        return []


def save_state(names):
    """Root's alone: the directory 0700, the file 0600, never written through a link."""
    folder = os.path.dirname(STATE)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    os.chmod(folder, 0o700)
    fd = os.open(STATE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        os.fchmod(handle.fileno(), 0o600)
        json.dump(names, handle)


def clear_state():
    try:
        os.remove(STATE)
    except FileNotFoundError:
        pass


def docker_active():
    """systemd's state for docker.service, and whether dockerd is up: active, and docker info answers."""
    state = sh(["systemctl", "is-active", "docker"]).stdout.strip()
    return state, state == "active" and sh(["docker", "info", "--format", "{{.ServerVersion}}"], timeout=30).returncode == 0


def wait_for_docker(deadline):
    while True:
        state, up = docker_active()
        if up or time.monotonic() >= deadline:
            return state, up
        time.sleep(2)


def journal():
    out = sh(["journalctl", "--unit", "docker", "--lines", str(JOURNAL_LINES), "--no-pager", "--output", "short-iso"])
    return [line[:300] for line in out.stdout.splitlines()[-JOURNAL_LINES:]]


def check(container, name, host_text):
    """The container's resolvers and getent, as the report's fields."""
    found = {"resolvers": [], "getent": "skipped", "problem": None}
    if not (container.get("State") or {}).get("Running"):
        found["problem"] = "it isn't running after its start"
        return found
    mode = (container.get("HostConfig") or {}).get("NetworkMode") or ""
    path = container.get("ResolvConfPath") or ""
    if mode == "none" or mode.startswith("container:") or not path:
        return found
    try:
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
    except OSError:
        found["problem"] = "its resolv.conf can't be read"
        return found
    found["resolvers"] = upstreams(text)
    found["problem"] = resolver_problem(text, host_text)
    looked = sh(["docker", "exec", container["Id"], "getent", "hosts", name], timeout=30)
    if looked.returncode in NO_COMMAND:
        found["getent"] = "none"
    elif looked.returncode == 0:
        found["getent"] = "ok"
    else:
        found["getent"] = "failed"
        found["problem"] = found["problem"] or "getent hosts " + name + " found nothing"
    return found


def listed(ids, saved):
    """The long-lived containers among those running (ids) and those an earlier run stopped and didn't start (saved),
    in order."""
    current = [c for c in inspect(ids) if long_lived(c)]
    left = [c for c in inspect(saved) if long_lived(c) and c["Id"] not in {x["Id"] for x in current}]
    return ordered(current + left)


def main(argv):
    name = argv[1]
    saved = load_state()
    running = sh(["docker", "ps", "--quiet", "--no-trunc"])
    # dockerd down (an earlier run's restart that never came back, say): nothing to list or stop now. The daemon is
    # restarted, and the containers are listed once it runs, from the saved list and what came back with it.
    down = running.returncode != 0
    containers = [] if down else listed(running.stdout.split(), saved)
    if not down:
        save_state([c["Id"] for c in containers])

    stopped = {}
    for container in reversed(containers):
        if (container.get("State") or {}).get("Running"):
            sh(["docker", "stop", "--time", str(STOP_SECONDS), container["Id"]], timeout=STOP_SECONDS + 60)
            stopped[container["Id"]] = time.monotonic()

    restart = sh(["systemctl", "restart", "docker"], timeout=300)
    state, up = wait_for_docker(time.monotonic() + DOCKER_WAIT)
    docker = {"active": up, "state": state or "unknown", "restart_status": restart.returncode}
    if not up:
        docker["journal"] = journal()
        names = [{"name": name_of(c), "tier": tier(c), "action": "not started"} for c in containers] if containers else \
            [{"name": i[:12], "action": "not started"} for i in saved]
        return {"docker": docker, "containers": names}
    if down:
        now_running = sh(["docker", "ps", "--quiet", "--no-trunc"])
        containers = listed(now_running.stdout.split() if now_running.returncode == 0 else [], saved)

    try:
        with open("/etc/resolv.conf", encoding="utf-8") as handle:
            host_text = handle.read()
    except OSError:
        host_text = ""

    report = []
    failed = []
    for container in containers:
        now = inspect_one(container["Id"])
        entry = {"name": name_of(container), "tier": tier(container)}
        if not now:
            entry.update(action="gone", problem="it was removed during the restart")
            report.append(entry)
            continue
        back = (now[0].get("State") or {}).get("Running")
        verb = "restart" if back else "start"
        done = sh(["docker", verb, container["Id"]], timeout=STOP_SECONDS + 120)
        entry["action"] = "restarted" if back else "started"
        if container["Id"] in stopped:
            entry["down_seconds"] = round(time.monotonic() - stopped[container["Id"]], 1)
        if done.returncode != 0:
            entry["problem"] = "docker " + verb + " failed: " + done.stderr.strip()[:200]
            failed.append(container["Id"])
            report.append(entry)
            continue
        entry.update(check((inspect_one(container["Id"]) or now)[0], name, host_text))
        report.append(entry)
    # Those that didn't start are kept for a Retry; the list goes once every one has.
    if failed:
        save_state(failed)
    else:
        clear_state()
    return {"docker": docker, "containers": report}


if __name__ == "__main__":
    print(json.dumps(main(sys.argv)))
