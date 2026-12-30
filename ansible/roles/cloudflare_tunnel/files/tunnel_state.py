#!/usr/bin/env python3
"""Cloudflare Tunnel's configuration and who is in maintenance (INSTANCE-MAINTENANCE, MAINTENANCE-JSON, CLOUDFLARE-TUNNEL-SERVICE).

Run as root on the tunnel's instance by the role, maintenance.yml and tunnel_read.yml. It prints one JSON object.

/etc/cloudflared/op-works.json is the truth about what visitors get: the tunnel's ID, the routes the role last applied,
each with its instance's name, and the names in maintenance. cloudflared's config.yml is always rendered from it, so a
route of an instance in maintenance goes to the maintenance page on this instance, and any other to its own.

A name in maintenance may have an answer of its own, {"code", "body"}, JSON sent in the page's place. The file is version 2
while any has one, so that a role from before there were answers stops at it: it would drop them. The page's server is
given them by hostname, in /etc/op-works-maintenance/answers.json, written from this file and never read back into it.

    tunnel_state.py plan  <json>    what apply would do, changing nothing
    tunnel_state.py apply <json>    a services run: main's routes, the names kept
    tunnel_state.py look  <json>    before a maintenance run: whether the page is needed, changing nothing
    tunnel_state.py turn  <json>    a maintenance run: one name added or removed, cloudflared restarted
    tunnel_state.py read            what is so now, changing nothing
    tunnel_state.py routes          the routes that are served, for tunnel_read.yml alone, changing nothing
    tunnel_state.py serves <json>   whether cloudflared serves these hostnames and is connected, changing nothing

plan and apply take {"tunnel", "routes", "copy", "answers", "renamed"}. copy: the names the console has in maintenance, or null from
a laptop. It is used only for an instance that had no route here before, and when there is no file (a rebuilt instance).
Nothing else a services run is given adds or removes a name: neither a restored console nor a run without it switches
anything. answers: {name: {"code", "body"}} for the names in copy that have one, used as copy is. A body is given in base64: the
playbook's templates never see it, and nothing here puts it anywhere but in those two files.

plan says too which https routes are new or changed, "check": the role looks at their apps' certificates before apply
(files/origins.py, TUNNEL-ORIGIN-CERT). One of an instance in maintenance goes to the page, so it isn't looked at: the file keeps
its hostname, in "unchecked", and look gives it when the instance is turned off. "new", which both may be given: this change installs
the tunnel. "held", which apply may be given: hostnames whose new route isn't taken. Each keeps the route it had, or has none, so it
is new again the next time. "had" in check says which. "instances", each instance's address by its name, as main has them: a route that
is kept goes to its instance's own address there, and is dropped when that isn't known, as it could be another's by now.

"before", which both may be given: the routes that the console last read here, used when there is no record and no configuration. A
rebuilt instance is then told a route that was never served from one that was, and plan says "rebuilt": the role holds back there, as
stopping would leave every hostname down. null: not known, and every route counts as served before.

renamed: the console's renames of instances, oldest first, [{"at", "from", "to"}], or null from a laptop. The names here are
those of the last run, and one may be another instance's since: the file keeps the time of the last rename it has taken
in, and every run that writes it takes in those after that, in order, before anything else.

look and turn take {"app", "turn", "answer", "renamed"}. answer: what app sends from now on, or null for the page. turn never
looks at main: the routes are the file's. With only the answer changed, cloudflared isn't restarted.

A switch counts once cloudflared started after its configuration was written: a run cut off between the two leaves the
old one loaded, and any restart would load the new one. Both times are whole seconds, and the same second counts as before.
"""
import base64
import binascii
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

DIR = "/etc/cloudflared"
PAGE = "/usr/local/share/op-works/maintenance.html"
ANSWERS = "/etc/op-works-maintenance/answers.json"
PAGE_URL = "http://127.0.0.1:20250"
READY_URL = "http://127.0.0.1:20241/ready"
UNIT = "cloudflared.service"
READY_WAIT = 60
PAGE_WAIT = 10
VERSION = 1
WITH_ANSWERS = 2
# The codes an answer can have (app/models/maintenance_answer.rb): Cloudflare puts its own page in place of the others.
CODES = {200, *range(400, 600)} - {502, 504, *range(520, 531)}
BODY = 4096


class Stop(Exception):
    """Why nothing more can be done, in a word the worker knows and in words for the log."""

    def __init__(self, outcome, why):
        super().__init__(why)
        self.outcome = outcome


def state_path():
    return os.path.join(DIR, "op-works.json")


def config_path():
    return os.path.join(DIR, "config.yml")


def no_number(name):
    raise ValueError(name)


def answer_of(found):
    """An answer as the file has it, or ValueError: its code is one that can be sent, and its body is JSON, as it was typed."""
    if not (isinstance(found, dict) and set(found) == {"code", "body"} and type(found["code"]) is int and found["code"] in CODES
            and isinstance(found["body"], str) and len(found["body"].encode()) <= BODY):
        raise ValueError("an answer needs a code that can be sent and a body")
    try:
        json.loads(found["body"], parse_constant=no_number)
    except RecursionError as error:
        raise ValueError("nested too deep") from error
    return found


def answer_given(given):
    """The same, from the playbook, which has the body in base64. None: the page."""
    if given is None:
        return None
    try:
        return answer_of({"code": given["code"], "body": base64.b64decode(given["body"], validate=True).decode()})
    except (KeyError, TypeError, ValueError, binascii.Error) as error:
        raise Stop("put_back", "the answer isn't JSON with a code that can be sent: nothing was changed") from error


def digest(answer):
    """What stands for an answer where it isn't shown (MaintenanceAnswer#digest)."""
    return hashlib.sha256(f"{answer['code']}\n{answer['body']}".encode()).hexdigest()


def load():
    """The file, or None when there is none. One that can't be read stops everything: it is never taken for empty."""
    try:
        with open(state_path(), encoding="utf-8") as file:
            found = json.load(file)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as error:
        raise Stop("unreadable", f"{state_path()} can't be read ({type(error).__name__}): put it right, or remove it and apply the services again") from error
    if not (isinstance(found, dict) and found.get("version") in (VERSION, WITH_ANSWERS) and isinstance(found.get("tunnel"), str)
            and isinstance(found.get("routes"), list) and all(isinstance(r, dict) and {"hostname", "vm", "port", "scheme", "origin"} <= set(r) for r in found["routes"])
            and isinstance(found.get("maintenance"), list) and all(isinstance(name, str) for name in found["maintenance"])
            and isinstance(found.get("renamed"), str) and isinstance(found.get("unchecked", []), list)):
        raise Stop("unreadable", f"{state_path()} isn't as this role writes it: put it right, or remove it and apply the services again")
    try:
        answers = {name: answer_of(answer) for name, answer in found.get("answers", {}).items()}
        if set(answers) - set(found["maintenance"]) or bool(answers) != (found["version"] == WITH_ANSWERS):
            raise ValueError("answers of names that aren't in maintenance")
    except (AttributeError, ValueError) as error:
        raise Stop("unreadable", f"{state_path()} has answers this role can't send: put it right, or remove it and apply the services again") from error
    return {**found, "answers": answers}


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
    answers = state["answers"]
    for rename in renamed or []:
        if rename["at"] <= last:
            continue
        last = rename["at"]
        names = {rename["to"] if name == rename["from"] else name for name in names}
        answers = {rename["to"] if name == rename["from"] else name: answer for name, answer in answers.items()}
        vms = [rename["to"] if vm == rename["from"] else vm for vm in vms]
    return {**state, "maintenance": sorted(names), "answers": answers, "routes": [{**route, "vm": vm} for route, vm in zip(state["routes"], vms)], "renamed": last}


def record_before(old, config, given):
    """What was served before this run, as far as routes go: the file's, with the renames in, or on a rebuilt instance what the console
    last read. None when neither is there."""
    if old is not None:
        return with_renames(old, given.get("renamed"))
    return {"routes": given["before"]} if config is None and given.get("before") is not None and not given.get("new") else None


def fresh(old, config, routes, new=False):
    """The https routes that are new, or go somewhere else than on the last run: to another instance or port, or from http. old:
    record_before's. Without one, what the configuration has; and without that either, none, as on a rebuilt instance that nothing is
    known of. new: this change installs the tunnel, so there every route is new."""
    if old is not None:
        known = {r["hostname"]: (r["vm"], r["port"], r["scheme"]) for r in old["routes"]}
        return [r for r in routes if r["scheme"] == "https" and known.get(r["hostname"]) != (r["vm"], r["port"], r["scheme"])]
    if config is None and not new:
        return []
    lines = (config or "").splitlines()
    known = {line.split(": ", 1)[1]: after.strip() for line, after in zip(lines, lines[1:]) if line.startswith("  - hostname: ")}
    return [r for r in routes if r["scheme"] == "https" and known.get(r["hostname"]) not in (f"service: {PAGE_URL}", f"service: https://{r['origin']}:{r['port']}")]


def unchecked(names, hostnames, routes):
    """What the file has of the https routes nobody looked at yet, those of these names: nothing at all when there is none."""
    left = sorted(r["hostname"] for r in routes if r["hostname"] in hostnames and r["vm"] in names and r["scheme"] == "https")
    return {"unchecked": left} if left else {}


def differs(old, new):
    """Whether the file must be written: not only for a rename of an instance that this tunnel has nothing of."""
    return old is None or {**old, "renamed": "", "version": 0} != {**new, "renamed": "", "version": 0}


def newly_on_the_page(config, text):
    """The hostnames that text sends to the page and config doesn't. Only they need one that answers: with the page down, an
    instance can still be taken off it, and a services run can still change everything else."""
    return on_the_page(text) - on_the_page(config)


def by_hostname(state):
    """What each hostname in maintenance gets: its instance's answer, or None for the page."""
    return {route["hostname"]: state["answers"].get(route["vm"]) for route in state["routes"] if route["vm"] in state["maintenance"]}


def read_answers():
    """What the page's server has: a file that isn't there, or isn't right, is none."""
    try:
        with open(ANSWERS, encoding="utf-8") as file:
            found = json.load(file)
        return found if isinstance(found, dict) else {}
    except (OSError, ValueError, RecursionError):
        return {}


def answers_differ(state):
    """Whether the server has something else for a hostname in maintenance. What it has for others is never asked for."""
    found = read_answers()
    return any(found.get(hostname) != answer for hostname, answer in by_hostname(state).items())


def put_answers(state, until=None):
    """The server's file from state, at once. until: the state that cloudflared still has loaded, whose hostnames keep their
    answers until it lets go of them: none gets the page in between."""
    wanted = by_hostname(state)
    kept = {hostname: answer for hostname, answer in {**(by_hostname(until) if until else {}), **wanted}.items() if answer}
    if kept == read_answers():
        return
    if kept:
        os.makedirs(os.path.dirname(ANSWERS), mode=0o755, exist_ok=True)
        os.chmod(os.path.dirname(ANSWERS), 0o755)
        replace(ANSWERS, json.dumps(kept, indent=2, sort_keys=True) + "\n", 0o644)
    elif os.path.exists(ANSWERS):
        os.remove(ANSWERS)


def applied(old, given, config):
    """The file as a services run leaves it: main's routes, and the names as they were."""
    routes = [{key: route[key] for key in ("hostname", "vm", "port", "scheme", "origin")} for route in given["routes"]]
    before = record_before(old, config, given)
    if given.get("held"):
        instances = given.get("instances") or {}
        had = {r["hostname"]: {**r, "origin": instances[r["vm"]]} for r in (before or {"routes": []})["routes"] if r["vm"] in instances}
        routes = [r for r in (had.get(r["hostname"]) if r["hostname"] in given["held"] else r for r in routes) if r]
    copy = set(given.get("copy") or [])
    copied = {name: answer_given(answer) for name, answer in (given.get("answers") or {}).items() if name in copy}
    if old is None:
        # No file: the console's copy, and whatever the configuration has on the page already, which stays there.
        kept = on_the_page(config)
        names = {r["vm"] for r in routes if r["vm"] in copy or r["hostname"] in kept}
        last = max([rename["at"] for rename in given.get("renamed") or []], default="")
        answers = copied
    else:
        old = with_renames(old, given.get("renamed"))
        names, last = set(old["maintenance"]), old["renamed"]
        routed = {r["vm"] for r in old["routes"]}
        if given.get("renamed") is None:
            refuse_unknown_rename(old, routes)
        first = {r["vm"] for r in routes if r["vm"] not in routed and r["vm"] in copy} - names
        names |= first
        answers = {**old["answers"], **{name: answer for name, answer in copied.items() if name in first}}
    later = {r["hostname"] for r in fresh(before, config, routes, given.get("new"))} | set((old or {}).get("unchecked", []))
    return {**unchecked(names, later, routes), "version": VERSION, "tunnel": given["tunnel"], "routes": routes, "maintenance": sorted(names), "renamed": last,
            "answers": {name: answer for name, answer in answers.items() if name in names}}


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
    found = {**state, "version": WITH_ANSWERS} if state["answers"] else {**{key: value for key, value in state.items() if key != "answers"}, "version": VERSION}
    replace(state_path(), json.dumps(found, indent=2, sort_keys=True) + "\n", 0o600)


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


def fetch(url, hostname=None):
    """(status, body, type) from this instance itself, never through a proxy, or None without an answer. hostname: whose
    visitor it asks as."""
    asked = urllib.request.Request(url, headers={"Host": hostname} if hostname else {})
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(asked, timeout=5) as answer:
            return answer.status, answer.read(), answer.headers.get("Content-Type")
    except urllib.error.HTTPError as error:
        return error.code, error.read(), error.headers.get("Content-Type")
    except (OSError, ValueError):
        return None


def ready():
    answer = fetch(READY_URL)
    return answer is not None and answer[0] == 200


def page_answers(hostname=None):
    """Whether the page's own content comes back, with a 503: not just anything on that port."""
    try:
        with open(PAGE, "rb") as file:
            return fetch(PAGE_URL + "/", hostname) == (503, file.read(), "text/html; charset=utf-8")
    except OSError:
        return False


def sends(hostname, answer):
    """Whether a visitor of hostname gets exactly this answer, or the page for None, from the page's server."""
    if answer is None:
        return page_answers(hostname)
    return fetch(PAGE_URL + "/", hostname) == (answer["code"], answer["body"].encode(), "application/json")


def all_send(state, hostnames):
    """The same for each of these hostnames that is in maintenance."""
    return all(sends(hostname, answer) for hostname, answer in by_hostname(state).items() if hostname in hostnames)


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
    before = record_before(old, config, given)
    had = {r["hostname"] for r in (before or {"routes": []})["routes"] if r["vm"] in (given.get("instances") or {})}
    check = [{**route, "had": route["hostname"] in had} for route in fresh(before, config, new["routes"], given.get("new")) if route["vm"] not in new["maintenance"]]
    return {"check": check, "rebuilt": old is None and before is not None, "changed": differs(known, new) or config != render(new) or answers_differ(new), "page": bool(new["maintenance"]), "maintenance": new["maintenance"]}


def apply(given):
    """The answers, the file, then the configuration. The role restarts cloudflared after it, when stale says so."""
    config = read_config()
    old = load()
    new = applied(old, given, config)
    changed = differs(old, new) or config != render(new) or answers_differ(new)
    newly = newly_on_the_page(config, render(new))
    put_answers(new, until=old)
    if newly and not wait_for(lambda: all_send(new, newly), PAGE_WAIT):
        if old:
            put_answers(old)
        raise Stop("no_page", "the maintenance page doesn't answer, so no route was changed")
    if differs(old, new):
        write_state(new)
    if config != render(new):
        write_config(render(new))
    return {"changed": changed, "maintenance": new["maintenance"]}


def turned(state, app, turn, answer=None):
    names = set(state["maintenance"])
    names = names | {app} if turn == "on" else names - {app}
    answers = {name: found for name, found in state["answers"].items() if name != app}
    state = {**{key: value for key, value in state.items() if key != "unchecked"}, **unchecked(names, state.get("unchecked", []), state["routes"])}
    return {**state, "maintenance": sorted(names), "answers": {**answers, app: answer} if turn == "on" and answer else answers}


def look(given):
    """Whether a switch can be made, whether the page must run for what is there after it, and the routes to look at first ("check")."""
    answer_given(given.get("answer"))
    state = load()
    if state is None:
        if given["turn"] == "off" and not on_the_page(read_config()):
            return {"outcome": "switched", "page": False}
        raise Stop("no_route", "this tunnel's services haven't been applied with maintenance yet")
    state = with_renames(state, given["renamed"])
    if given["turn"] == "on" and given["app"] not in {r["vm"] for r in state["routes"]}:
        raise Stop("no_route", f"no route on this tunnel goes to {given['app']} yet")
    waiting = state.get("unchecked", []) if given["turn"] == "off" else []
    return {"page": bool(turned(state, given["app"], given["turn"])["maintenance"]),
            "check": [r for r in state["routes"] if r["vm"] == given["app"] and r["hostname"] in waiting and r["scheme"] == "https"]}


def turn(given):
    found = look(given)
    if found.get("outcome"):
        return {**found, "maintenance": []}
    old, config = load(), read_config()
    new = turned(with_renames(old, given["renamed"]), given["app"], given["turn"], answer_given(given.get("answer")))
    text = render(new)
    if config != text:
        wrong = validate(text)
        if wrong:
            raise Stop("put_back", f"cloudflared refuses the new configuration: nothing was changed ({wrong})")
    put_answers(new, until=old)
    needed = newly_on_the_page(config, text) | ({r["hostname"] for r in new["routes"] if r["vm"] == given["app"]} if given["turn"] == "on" else set())
    if needed and not wait_for(lambda: all_send(new, needed), PAGE_WAIT):
        put_answers(old)
        raise Stop("put_back", "the maintenance page doesn't answer as it should: nothing was changed")
    if differs(old, new):
        write_state(new)
    if config != text:
        write_config(text)
    if (loaded() and wait_for(ready, READY_WAIT)) or (restart() and loaded()):
        put_answers(new)
        return {"outcome": "switched", "maintenance": new["maintenance"]}
    return put_back(old, new, config)


def put_back(old, new, config):
    """The old file, answers and configuration, and cloudflared on them. A configuration edited by hand isn't put back: the
    file's is."""
    write_state(old)
    put_answers(old, until=new)
    write_config(render(old))
    if restart() and loaded():
        put_answers(old)
        return {"outcome": "put_back", "why": "the tunnel didn't connect with the new configuration", "maintenance": old["maintenance"], "by_hand": config != render(old)}
    return {"outcome": "tunnel_down", "why": "the tunnel didn't connect again", "maintenance": old["maintenance"]}


def read():
    """What tunnel_read.yml reports: the names, and each thing that makes a switch count. None of the file's routes, and of an
    answer only its digest. wrong: the names whose visitors get something else than the file says from the page's server."""
    config = read_config()
    try:
        state = load()
    except Stop:
        return {"file": "unreadable", "names": [], "matches": False, "loaded": loaded(), "ready": ready(), "page": page_answers()}
    if state is None:
        return {"file": "none", "names": [], "matches": not on_the_page(config), "loaded": loaded(), "ready": ready(), "page": page_answers()}
    page = page_answers()
    vms = {route["hostname"]: route["vm"] for route in state["routes"]}
    return {"file": "there", "names": state["maintenance"], "renamed": state["renamed"], "matches": config == render(state), "loaded": loaded(), "ready": ready(), "page": page,
            "answers": {name: digest(answer) for name, answer in state["answers"].items()},
            "wrong": sorted({vms[hostname] for hostname, answer in by_hostname(state).items() if not sends(hostname, answer)}) if page else []}


def routes():
    """The file's routes, with the instances' names as it has them, and those whose app nobody has looked at yet. null without a file."""
    try:
        state = load()
    except Stop:
        state = None
    if state is None:
        return {"routes": None}
    return {"routes": [{key: r[key] for key in ("hostname", "vm", "port", "scheme")} for r in state["routes"]], "unchecked": state.get("unchecked", []), "renamed": state["renamed"]}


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
        found = read() if argv[1:] == ["read"] else routes() if argv[1:] == ["routes"] else {"stale": not loaded()} if argv[1:] == ["stale"] else commands[argv[1]](json.loads(argv[2]))
    except Stop as stop:
        found = {"outcome": stop.outcome, "why": str(stop)}
    print(json.dumps(found))
    return 1 if argv[1] in ("plan", "apply") and "outcome" in found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
