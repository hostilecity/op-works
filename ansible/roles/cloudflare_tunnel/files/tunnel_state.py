#!/usr/bin/env python3
"""Cloudflare Tunnel's configuration and who is in maintenance (INSTANCE-MAINTENANCE, CLOUDFLARE-TUNNEL-SERVICE).

Run as root on the tunnel's instance by the role, maintenance.yml and tunnel_read.yml. It prints one JSON object.

/etc/cloudflared/op-works.json is the truth about what visitors get: the tunnel's ID, the routes the role last applied,
each with its instance's name, and the names in maintenance. cloudflared's config.yml is always rendered from it, so a
route of an instance in maintenance goes to the maintenance page on this instance, and any other to its own.

    tunnel_state.py plan  <json>    what apply would do, changing nothing
    tunnel_state.py apply <json>    a services run: main's routes, the names kept
    tunnel_state.py look  <json>    before a maintenance run: whether the page is needed, changing nothing
    tunnel_state.py turn  <json>    a maintenance run: one name added or removed, cloudflared restarted
    tunnel_state.py read            what is so now, changing nothing
    tunnel_state.py serves <json>   whether cloudflared serves these hostnames and is connected, changing nothing

plan and apply take {"tunnel", "routes", "copy", "renamed"}. copy: the names the console has in maintenance, or null from
a laptop. It is used only for an instance that had no route here before, and when there is no file (a rebuilt instance).
Nothing else a services run is given adds or removes a name: neither a restored console nor a run without it switches
anything.

renamed: the console's renames of instances, oldest first, [{"at", "from", "to"}], or null from a laptop. The names here are
those of the last run, and one may be another instance's since: the file keeps the time of the last rename it has taken
in, and every run that writes it takes in those after that, in order, before anything else.

look and turn take {"app", "turn", "renamed"}. turn never looks at main: the routes are the file's.

A switch counts once cloudflared started after its configuration was written: a run cut off between the two leaves the
old one loaded, and any restart would load the new one. Both times are whole seconds, and the same second counts as before.
"""
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

DIR = "/etc/cloudflared"
PAGE = "/usr/local/share/op-works/maintenance.html"
PAGE_URL = "http://127.0.0.1:20250"
READY_URL = "http://127.0.0.1:20241/ready"
UNIT = "cloudflared.service"
READY_WAIT = 60
PAGE_WAIT = 10
VERSION = 1


class Stop(Exception):
    """Why nothing more can be done, in a word the worker knows and in words for the log."""

    def __init__(self, outcome, why):
        super().__init__(why)
        self.outcome = outcome


def state_path():
    return os.path.join(DIR, "op-works.json")


def config_path():
    return os.path.join(DIR, "config.yml")


def load():
    """The file, or None when there is none. One that can't be read stops everything: it is never taken for empty."""
    try:
        with open(state_path(), encoding="utf-8") as file:
            found = json.load(file)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as error:
        raise Stop("unreadable", f"{state_path()} can't be read ({type(error).__name__}): put it right, or remove it and apply the services again") from error
    if not (isinstance(found, dict) and found.get("version") == VERSION and isinstance(found.get("tunnel"), str)
            and isinstance(found.get("routes"), list) and all(isinstance(r, dict) and {"hostname", "vm", "port", "scheme", "origin"} <= set(r) for r in found["routes"])
            and isinstance(found.get("maintenance"), list) and all(isinstance(name, str) for name in found["maintenance"])
            and isinstance(found.get("renamed"), str)):
        raise Stop("unreadable", f"{state_path()} isn't as this role writes it: put it right, or remove it and apply the services again")
    return found


def read_config():
    try:
        with open(config_path(), encoding="utf-8") as file:
            return file.read()
    except FileNotFoundError:
        return None


def render(state):
    """cloudflared's configuration. With no name in maintenance, byte for byte what the role wrote before there was any."""
    lines = ["# Managed by Ansible (roles/cloudflare_tunnel) from the routes in the services file on main. Don't edit by hand.",
             f"tunnel: {state['tunnel']}",
             "# Handed to the service by systemd (LoadCredential), from /etc/cloudflared/credentials.json.",
             "credentials-file: /run/credentials/cloudflared.service/tunnel.json",
             "no-autoupdate: true",
             "ingress:"]
    for route in sorted(state["routes"], key=lambda r: r["hostname"]):
        lines.append(f"  - hostname: {route['hostname']}")
        if route["vm"] in state["maintenance"]:
            lines.append(f"    service: {PAGE_URL}")
            continue
        lines.append(f"    service: {route['scheme']}://{route['origin']}:{route['port']}")
        if route["scheme"] == "https":
            lines += ["    originRequest:", f"      originServerName: {route['hostname']}"]
    lines.append("  - service: http_status:404")
    return "\n".join(lines) + "\n"


def on_the_page(config):
    """The hostnames a configuration sends to the page."""
    lines = (config or "").splitlines()
    return {line.split(": ", 1)[1] for line, after in zip(lines, lines[1:]) if line.startswith("  - hostname: ") and after == f"    service: {PAGE_URL}"}


def with_renames(state, renamed):
    """The file with the renames since it was last written taken in: the names, and the routes' instances."""
    names, vms, last = set(state["maintenance"]), [route["vm"] for route in state["routes"]], state["renamed"]
    for rename in renamed or []:
        if rename["at"] <= last:
            continue
        last = rename["at"]
        names = {rename["to"] if name == rename["from"] else name for name in names}
        vms = [rename["to"] if vm == rename["from"] else vm for vm in vms]
    return {**state, "maintenance": sorted(names), "routes": [{**route, "vm": vm} for route, vm in zip(state["routes"], vms)], "renamed": last}


def differs(old, new):
    """Whether the file must be written: not only for a rename of an instance that this tunnel has nothing of."""
    return old is None or {**old, "renamed": ""} != {**new, "renamed": ""}


def newly_on_the_page(config, text):
    """Whether text sends a hostname to the page that config doesn't. Only that needs a page that answers: with the page
    down, an instance can still be taken off it, and a services run can still change everything else."""
    return bool(on_the_page(text) - on_the_page(config))


def applied(old, given, config):
    """The file as a services run leaves it: main's routes, and the names as they were."""
    routes = [{key: route[key] for key in ("hostname", "vm", "port", "scheme", "origin")} for route in given["routes"]]
    copy = set(given.get("copy") or [])
    if old is None:
        # No file: the console's copy, and whatever the configuration has on the page already, which stays there.
        kept = on_the_page(config)
        names = {r["vm"] for r in routes if r["vm"] in copy or r["hostname"] in kept}
        last = max([rename["at"] for rename in given.get("renamed") or []], default="")
    else:
        old = with_renames(old, given.get("renamed"))
        names, last = set(old["maintenance"]), old["renamed"]
        routed = {r["vm"] for r in old["routes"]}
        if given.get("renamed") is None:
            refuse_unknown_rename(old, routes)
        names |= {r["vm"] for r in routes if r["vm"] not in routed and r["vm"] in copy}
    return {"version": VERSION, "tunnel": given["tunnel"], "routes": routes, "maintenance": sorted(names), "renamed": last}


def refuse_unknown_rename(old, routes):
    """From a laptop, a hostname on the page whose route names another instance now: it was sent to another, or its own was
    renamed, and only the console knows which. The app would be back for the second, so nothing is changed."""
    shown = {r["hostname"] for r in old["routes"] if r["vm"] in old["maintenance"]}
    lost = sorted(r["hostname"] for r in routes if r["hostname"] in shown and r["vm"] not in old["maintenance"])
    if lost:
        raise Stop("renamed", f"{', '.join(lost)} shows the maintenance page and goes to another instance now. Only the console knows whether its instance was renamed: "
                              "apply the services from there. Nothing was changed")


def replace(path, text, mode, group=None):
    """Written beside it, then put in its place in one step, so a run cut off leaves the old one or the new one."""
    beside = f"{path}.new"
    with open(os.open(beside, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode), "w", encoding="utf-8") as file:
        os.fchmod(file.fileno(), mode)
        if group is not None:
            os.fchown(file.fileno(), 0, group)
        file.write(text)
        file.flush()
        os.fsync(file.fileno())
    os.replace(beside, path)
    folder = os.open(os.path.dirname(path), os.O_RDONLY)
    try:
        os.fsync(folder)
    finally:
        os.close(folder)


def write_state(state):
    replace(state_path(), json.dumps(state, indent=2, sort_keys=True) + "\n", 0o600)


def next_second():
    """Waits until the second the configuration was written in is over, so that a restart after this counts as one."""
    while time.time() < int(os.stat(config_path()).st_mtime) + 1:
        time.sleep(0.05)


def write_config(text):
    replace(config_path(), text, 0o640, os.stat(DIR).st_gid)
    next_second()


def sh(argv, timeout=150):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        return subprocess.CompletedProcess(argv, 124, "", type(error).__name__)


def started():
    """When cloudflared last started, in whole seconds, or None when it doesn't run."""
    shown = sh(["systemctl", "show", "--timestamp=unix", "--property=ActiveState,ActiveEnterTimestamp", "--", UNIT]).stdout
    found = dict(line.split("=", 1) for line in shown.splitlines() if "=" in line)
    stamp = found.get("ActiveEnterTimestamp", "")
    return int(stamp[1:]) if found.get("ActiveState") == "active" and stamp[1:].isdigit() else None


def loaded():
    """Whether cloudflared started after its configuration was last written."""
    since = started()
    try:
        return since is not None and since > int(os.stat(config_path()).st_mtime)
    except FileNotFoundError:
        return False


def fetch(url):
    """(status, body) from this instance itself, never through a proxy, or None without an answer."""
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(url, timeout=5) as answer:
            return answer.status, answer.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()
    except (OSError, ValueError):
        return None


def ready():
    answer = fetch(READY_URL)
    return answer is not None and answer[0] == 200


def page_answers():
    """Whether the page's own content comes back, with a 503: not just anything on that port."""
    try:
        with open(PAGE, "rb") as file:
            return fetch(PAGE_URL + "/") == (503, file.read())
    except OSError:
        return False


def wait_for(check, seconds):
    deadline = time.time() + seconds
    while not check():
        if time.time() >= deadline:
            return False
        time.sleep(1)
    return True


def restart():
    """Restarted, and connected again."""
    next_second()
    return sh(["systemctl", "restart", UNIT]).returncode == 0 and wait_for(ready, READY_WAIT)


def validate(text):
    beside = f"{config_path()}.check"
    try:
        replace(beside, text, 0o600)
        checked = sh(["cloudflared", "tunnel", "--config", beside, "ingress", "validate"])
        return None if checked.returncode == 0 else (checked.stderr or checked.stdout or "no reason given").strip()[:300]
    finally:
        os.remove(beside)


def plan(given):
    config = read_config()
    old = load()
    new = applied(old, given, config)
    # A rename alone isn't drift: the record takes it in at its next write.
    known = old and with_renames(old, given.get("renamed"))
    return {"changed": differs(known, new) or config != render(new), "page": bool(new["maintenance"]), "maintenance": new["maintenance"]}


def apply(given):
    """The file first, then the configuration. The role restarts cloudflared after it, when stale says so."""
    config = read_config()
    old = load()
    new = applied(old, given, config)
    if newly_on_the_page(config, render(new)) and not wait_for(page_answers, PAGE_WAIT):
        raise Stop("no_page", "the maintenance page doesn't answer, so no route was changed")
    if differs(old, new):
        write_state(new)
    if config != render(new):
        write_config(render(new))
    return {"changed": differs(old, new) or config != render(new), "maintenance": new["maintenance"]}


def turned(state, app, turn):
    names = set(state["maintenance"])
    names = names | {app} if turn == "on" else names - {app}
    return {**state, "maintenance": sorted(names)}


def look(given):
    """Whether a switch can be made, and whether the page must run for what is there after it."""
    state = load()
    if state is None:
        if given["turn"] == "off" and not on_the_page(read_config()):
            return {"outcome": "switched", "page": False}
        raise Stop("no_route", "this tunnel's services haven't been applied with maintenance yet")
    state = with_renames(state, given["renamed"])
    if given["turn"] == "on" and given["app"] not in {r["vm"] for r in state["routes"]}:
        raise Stop("no_route", f"no route on this tunnel goes to {given['app']} yet")
    return {"page": bool(turned(state, given["app"], given["turn"])["maintenance"])}


def turn(given):
    found = look(given)
    if found.get("outcome"):
        return {**found, "maintenance": []}
    old, config = load(), read_config()
    new = turned(with_renames(old, given["renamed"]), given["app"], given["turn"])
    text = render(new)
    if (given["turn"] == "on" or newly_on_the_page(config, text)) and not wait_for(page_answers, PAGE_WAIT):
        raise Stop("put_back", "the maintenance page doesn't answer: nothing was changed")
    if config != text:
        wrong = validate(text)
        if wrong:
            raise Stop("put_back", f"cloudflared refuses the new configuration: nothing was changed ({wrong})")
    if differs(old, new):
        write_state(new)
    if config != text:
        write_config(text)
    if loaded() and wait_for(ready, READY_WAIT):
        return {"outcome": "switched", "maintenance": new["maintenance"]}
    if restart() and loaded():
        return {"outcome": "switched", "maintenance": new["maintenance"]}
    return put_back(old, config)


def put_back(old, config):
    """The old file and configuration, and cloudflared on them. A configuration edited by hand isn't put back: the file's is."""
    write_state(old)
    write_config(render(old))
    if restart() and loaded():
        return {"outcome": "put_back", "why": "the tunnel didn't connect with the new configuration", "maintenance": old["maintenance"], "by_hand": config != render(old)}
    return {"outcome": "tunnel_down", "why": "the tunnel didn't connect again", "maintenance": old["maintenance"]}


def read():
    """What tunnel_read.yml reports: the names, and each thing that makes a switch count. None of the file's routes."""
    config = read_config()
    try:
        state = load()
    except Stop:
        return {"file": "unreadable", "names": [], "matches": False, "loaded": loaded(), "ready": ready(), "page": page_answers()}
    if state is None:
        return {"file": "none", "names": [], "matches": not on_the_page(config), "loaded": loaded(), "ready": ready(), "page": page_answers()}
    return {"file": "there", "names": state["maintenance"], "renamed": state["renamed"], "matches": config == render(state), "loaded": loaded(), "ready": ready(), "page": page_answers()}


def serves(given):
    """Before a hostname's DNS record moves to this tunnel: cloudflared here has its route loaded, and is connected."""
    state = load()
    missing = sorted(set(given["hostnames"]) - {route["hostname"] for route in (state or {"routes": []})["routes"]})
    if missing:
        raise Stop("no_route", f"no route on this tunnel for {', '.join(missing)}")
    if read_config() != render(state):
        raise Stop("not_loaded", "cloudflared's configuration isn't what the routes say")
    if not wait_for(lambda: loaded() and ready(), READY_WAIT):
        raise Stop("not_connected", "cloudflared isn't connected with its routes as they are now")
    return {"serves": True}


def main(argv):
    commands = {"plan": plan, "apply": apply, "look": look, "turn": turn, "serves": serves}
    try:
        found = read() if argv[1:] == ["read"] else {"stale": not loaded()} if argv[1:] == ["stale"] else commands[argv[1]](json.loads(argv[2]))
    except Stop as stop:
        found = {"outcome": stop.outcome, "why": str(stop)}
    print(json.dumps(found))
    return 1 if argv[1] in ("plan", "apply") and "outcome" in found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
