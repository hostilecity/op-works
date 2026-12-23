#!/usr/bin/env python3
"""Restart Docker and a VM's long-lived containers, then check their resolvers (MOVE-RESTARTS-SERVICES, FR-6.7).

Run as root by services_restart.yml, once no runner job runs:

    services_restart.py <name>                 Docker and every long-lived container, as below
    services_restart.py <name> <container> [retry]
                                               that container alone, then its check; Docker isn't restarted. One that isn't
                                               running is refused, since docker restart would start it: an old release's,
                                               say, beside the new one. retry: the restart before this one left it so
    services_restart.py --read                 what the Docker tab shows (SERVICE-TABS-DOCKER), changing nothing
    services_restart.py --prune                removes the images no container uses

<name> is the name each container looks up with getent where its image has getent: the VM's own DNS name, which
OPNsense's Unbound answers through the tenant's DNS rule, so the check needs no egress.

1. Lists the long-lived containers: running ones with a restart policy of always or unless-stopped, or Kamal's labels
   (service, and role for an app), never one started with --rm. Those an earlier run stopped and didn't start again
   (it stopped part way, or a start failed) are kept in STATE and added, so a Retry starts them, unless another took
   their place (replaced_by). The restart of one container keeps its own there too. When dockerd is down,
   nothing is listed or stopped: it is restarted first, and the list is taken once it runs.
2. Stops them in reverse order: kamal-proxy, then the apps, then their dependencies.
3. Restarts docker.service and waits until systemd says it's active and docker info answers. If it doesn't within
   DOCKER_WAIT seconds, it starts no container and reports the service's state and its last journal lines.
4. Starts them in order: dependencies (postgres and other accessories) first, then the apps, kamal-proxy last. One
   with restart policy always is already back with the daemon: it's restarted again in its place.
5. Checks each: its resolv.conf's upstream resolvers (the "# ExtServers:" line behind Docker's embedded 127.0.0.11)
   must be the host's nameservers, never loopback or none; and, where the image has getent, that it resolves <name>.

Prints one JSON object on stdout, which the play hands back to the worker. A container's environment, command and labels
can hold secrets: no mode prints any of them.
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
NOT_RUNNING = "it isn't running after its start"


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
        found["problem"] = NOT_RUNNING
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


def identity(container):
    """What a deploy replaces a container by: Kamal's app, role and destination, or Compose's project, service and number,
    since replicas run side by side. None for a one-off run, and for one that is only ever made again under its own name,
    as kamal-proxy."""
    labels = (container.get("Config") or {}).get("Labels") or {}
    if (container.get("HostConfig") or {}).get("AutoRemove") or labels.get("com.docker.compose.oneoff", "").lower() == "true":
        return None
    if labels.get("service") and labels.get("role"):
        return ("kamal", labels["service"], labels["role"], labels.get("destination"))
    if labels.get("com.docker.compose.project"):
        return ("compose", labels["com.docker.compose.project"], labels.get("com.docker.compose.service"), labels.get("com.docker.compose.container-number"))
    return None


def status(container):
    return (container.get("State") or {}).get("Status")


def is_up(container):
    return status(container) in ("running", "restarting")


def created(container):
    """When it was made, to compare: Docker leaves out a fraction's last zeros, so the text alone doesn't sort."""
    second, _, fraction = (container.get("Created") or "").rstrip("Z").partition(".")
    return second, fraction.ljust(9, "0")


def replaced_by(container, everything, saved):
    """The one in its place, or None. The one rule of what is never started: a container that is down, while another of the
    same identity is up, or a newer one is paused or saved (a restart left it down). An older one that is up is a rollback.
    A newer one that is only stopped is a deploy that failed: Kamal stops it and leaves it there, and the older one is the
    release that works."""
    mine = identity(container)
    if not mine or is_up(container):
        return None
    others = [c for c in everything if c["Id"] != container["Id"] and identity(c) == mine]
    found = [c for c in others if is_up(c)] or \
        [c for c in others if created(c) > created(container) and (status(c) == "paused" or c["Id"] in saved)]
    return max(found, key=created, default=None)


def replaced_words(container, by):
    words = name_of(container) + " was replaced by " + name_of(by)
    if is_up(by):
        return words
    words += ", which is paused: unpause it by hand" if status(by) == "paused" else ", which isn't running: restart that one"
    return words + (", or deploy again" if kind(by) == "app" else "")


def every_container():
    return inspect(sh(["docker", "ps", "--all", "--quiet", "--no-trunc"]).stdout.split())


def listed(ids, saved):
    """The long-lived containers among those running (ids) and those an earlier run stopped and didn't start (saved),
    in order. None that another replaced, which so leaves the list."""
    everything = every_container()
    wanted = {*ids, *saved}
    return ordered(c for c in everything if c["Id"] in wanted and long_lived(c) and not replaced_by(c, everything, saved))


def host_resolv():
    try:
        with open("/etc/resolv.conf", encoding="utf-8") as handle:
            return handle.read()
    except OSError:
        return ""


def restart_one(name, wanted, retry=False):
    """One container, by its name: looked up here again, since it may have gone since the tab was read."""
    if not docker_active()[1]:
        return {"docker": {"active": False}, "containers": [], "error": "Docker isn't running"}
    found = [c for c in inspect_one(wanted) if name_of(c) == wanted]
    if not found:
        return {"docker": {"active": True}, "containers": [], "error": wanted + " isn't there any more"}
    if not retry and not is_up(found[0]):
        return {"docker": {"active": True}, "containers": [], "error": wanted + " isn't running, so it wasn't restarted"}
    saved = load_state()
    everything = every_container()
    by = replaced_by(found[0], everything, saved)
    if by:
        if is_up(by) and found[0]["Id"] in saved:
            save_state([i for i in saved if i != found[0]["Id"]])
        return {"docker": {"active": True}, "containers": [], "error": replaced_words(found[0], by)}
    entry = {"name": wanted, "tier": tier(found[0]), "kind": kind(found[0]), "action": "restarted"}
    # Saved as one that is down until it is back, for a Restart all or a Retry after this. One that is up is the release in
    # use, after a rollback too, so no other of its identity stays saved: that one would be started in its place if this fails.
    mine = identity(found[0]) if is_up(found[0]) else None
    dropped = {found[0]["Id"], *(c["Id"] for c in everything if mine and identity(c) == mine)}
    others = [i for i in saved if i not in dropped]
    save_state([*others, found[0]["Id"]])
    before = time.monotonic()
    done = sh(["docker", "restart", "--time", str(STOP_SECONDS), found[0]["Id"]], timeout=STOP_SECONDS + 120)
    entry["down_seconds"] = round(time.monotonic() - before, 1)
    if done.returncode != 0:
        entry["problem"] = "it didn't start again"
    else:
        entry.update(check((inspect_one(found[0]["Id"]) or found)[0], name, host_resolv()))
        if entry["problem"] != NOT_RUNNING:
            save_state(others) if others else clear_state()
    return {"docker": {"active": True}, "containers": [entry]}


MOST_CONTAINERS = 60
MOST_IMAGES = 60
UNITS = {"B": 1, "kB": 10**3, "KB": 10**3, "MB": 10**6, "GB": 10**9, "TB": 10**12}


def size_of(text):
    """Docker's "6.8GB (60%)" in bytes, or None."""
    match = re.match(r"([0-9.]+(?:e[+-]?[0-9]+)?)\s*([kKMGT]?B)\b", text or "")
    return round(float(match.group(1)) * UNITS[match.group(2)]) if match else None


def kind(container):
    labels = (container.get("Config") or {}).get("Labels") or {}
    image = ((container.get("Config") or {}).get("Image") or "").split("@")[0].rsplit("/", 1)[-1].split(":")[0]
    if tier(container) == 2:
        return "proxy"
    if "service" in labels and "role" in labels:
        return "app"
    return "postgres" if image == "postgres" else "other"


def ports(container):
    """The ports the host answers on for it, once each: those only the host itself can reach say so."""
    found = set()
    for bound in ((container.get("NetworkSettings") or {}).get("Ports") or {}).values():
        for one in bound or []:
            local = (one.get("HostIp") or "").startswith("127.") or one.get("HostIp") == "::1"
            if (one.get("HostPort") or "").isdigit():
                found.add((int(one["HostPort"]), local))
    return [{"port": port, "local": local} for port, local in sorted(found)]


def looks_up_names(container, host_text):
    """Whether its lookups go to the host's nameservers; None when that can't be said."""
    mode = (container.get("HostConfig") or {}).get("NetworkMode") or ""
    path = container.get("ResolvConfPath") or ""
    if not (container.get("State") or {}).get("Running") or mode in ("none", "host") or mode.startswith("container:") or not path:
        return None
    try:
        with open(path, encoding="utf-8") as handle:
            return resolver_problem(handle.read(), host_text) is None
    except OSError:
        return None


def described(container, host_text):
    state = container.get("State") or {}
    config = container.get("Config") or {}
    policy = ((container.get("HostConfig") or {}).get("RestartPolicy") or {}).get("Name") or "no"
    return {"name": name_of(container), "kind": kind(container), "tier": tier(container), "state": state.get("Status"),
            "health": (state.get("Health") or {}).get("Status"), "since": state.get("StartedAt") if state.get("Running") else state.get("FinishedAt"),
            "restarts": container.get("RestartCount") or 0, "image": (config.get("Image") or "").split("@")[0], "image_id": container.get("Image"),
            "ports": ports(container), "starts_itself": policy in LONG_LIVED_POLICIES, "long_lived": long_lived(container),
            "looks_up_names": looks_up_names(container, host_text)}


def image_name(image):
    tags = image.get("RepoTags") or []
    if tags:
        return tags[0]
    digests = image.get("RepoDigests") or []
    return digests[0].split("@")[0] + ", older" if digests else (image.get("Id") or "").replace("sha256:", "")[:12]


def images():
    out = sh(["docker", "image", "ls", "--quiet", "--no-trunc"])
    ids = sorted(set(out.stdout.split()))
    if not ids:
        return []
    found = sh(["docker", "image", "inspect", *ids])
    try:
        return json.loads(found.stdout)
    except ValueError:
        return []


def read():
    state, up = docker_active()
    if not up:
        return {"active": False, "state": state}
    everything = every_container()
    saved = load_state()
    kept = [c for c in everything if not (c.get("HostConfig") or {}).get("AutoRemove")]
    here = images()
    used = {c.get("Image") for c in everything}
    unused = sorted((i for i in here if i.get("Id") not in used), key=lambda i: -(i.get("Size") or 0))
    digests = {i.get("Id"): [d.split("@")[1] for d in i.get("RepoDigests") or [] if "@" in d] for i in here}
    disk = {}
    for line in sh(["docker", "system", "df", "--format", "{{json .}}"], timeout=300).stdout.splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        disk[row.get("Type")] = {"bytes": size_of(row.get("Size")), "freed": size_of(row.get("Reclaimable"))}
    host_text = host_resolv()
    containers = [dict(described(c, host_text), replaced=bool(replaced_by(c, everything, saved)), digests=digests.get(c.get("Image"), [])) for c in ordered(kept)]
    return {"active": True, "version": sh(["docker", "version", "--format", "{{.Server.Version}}"]).stdout.strip(),
            "containers": containers[:MOST_CONTAINERS], "more_containers": max(len(containers) - MOST_CONTAINERS, 0), "disk": disk,
            "unused": [{"name": image_name(i), "bytes": i.get("Size")} for i in unused[:MOST_IMAGES]], "unused_count": len(unused)}


def prune():
    if not docker_active()[1]:
        return {"error": "Docker isn't running"}
    before = {i.get("Id") for i in images()}
    done = sh(["docker", "image", "prune", "--all", "--force"], timeout=1200)
    if done.returncode != 0:
        return {"error": "Docker couldn't remove them"}
    freed = re.search(r"^Total reclaimed space: (.+)$", done.stdout, re.M)
    return {"removed": len(before - {i.get("Id") for i in images()}), "bytes": size_of(freed.group(1)) if freed else None}


def main(argv):
    if argv[1] == "--read":
        return read()
    if argv[1] == "--prune":
        return prune()
    if len(argv) > 2 and argv[2]:
        return restart_one(argv[1], argv[2], argv[3:] == ["retry"])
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

    host_text = host_resolv()

    report = []
    failed = []
    for container in containers:
        now = inspect_one(container["Id"])
        entry = {"name": name_of(container), "tier": tier(container), "kind": kind(container)}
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
        if entry["problem"] == NOT_RUNNING:
            failed.append(container["Id"])
        report.append(entry)
    # Those that didn't start are kept for a Retry; the list goes once every one has.
    if failed:
        save_state(failed)
    else:
        clear_state()
    return {"docker": docker, "containers": report}


if __name__ == "__main__":
    print(json.dumps(main(sys.argv)))
