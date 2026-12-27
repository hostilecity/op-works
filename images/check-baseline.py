#!/usr/bin/env python3
"""Whether this machine is what its image family's baseline says (UBI-GATES, ADR 0020 section 6): the image test boot's
baseline gate. It is in no image: tf-config/test-boot hands it to the test VM in its user data, with the family's file from
images/baselines as JSON. It changes nothing, asks no server, and needs only Python.

  python3 -I check-baseline.py <baseline.json>

Prints "ok", or every difference on one line, each naming what was found ("snapd installed"). What can't be read is a
difference too. It reads what fleet-security's agent reads (its agent/src/facts), so that an image that passes shows no
difference there once it is a host."""
import json
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

LONGEST = 190  # the gate's reason has 200 characters
NO = {"no", "false", "without", "off", "disable", "0"}  # as apt reads them


class Unread(Exception):
    """Why something couldn't be read."""


class Machine:
    """The machine it runs on. The tests have one of their own, made of files."""

    def text(self, path):
        try:
            return Path(path).read_text()
        except FileNotFoundError:
            return None
        except (OSError, UnicodeDecodeError) as error:
            raise Unread(f"{path} ({type(error).__name__})") from None

    def names(self, folder):
        try:
            return sorted(path.name for path in Path(folder).iterdir())
        except FileNotFoundError:
            return []

    def run(self, *command, allowed=(0,)):
        try:
            done = subprocess.run(command, capture_output=True, text=True, timeout=30, check=False)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise Unread(f"{command[0]} ({type(error).__name__})") from None
        if done.returncode not in allowed:
            raise Unread(f"{' '.join(command[:2])} (exit {done.returncode})")
        return done.stdout


# Package sources


def unsigned(options):
    """Whether a source's options, by name, let apt take its packages without a signature."""
    return any(options.get(name, "no").lower() not in NO for name in ("trusted", "allow-insecure"))


def one_line(path, text):
    """/etc/apt/sources.list's form: deb [options] URI SUITE [COMPONENT...]."""
    for number, line in enumerate(text.splitlines(), 1):
        line = line.split("#")[0].strip()
        if not line or line.startswith("deb-src"):
            continue
        found = re.fullmatch(r"deb\s+(?:\[([^\]]*)\]\s*)?(\S*\[[^\]]*\]\S*|\S+)\s+(\S+)((?:\s+\S+)*)", line)
        if not found:
            raise Unread(f"{path} line {number}")
        options = dict(option.lower().partition("=")[::2] for option in (found[1] or "").split())
        yield found[2], found[3], found[4].split(), unsigned(options)


def deb822(path, text):
    """The .sources form: stanzas of fields, a field going on in the lines that start with a blank."""
    lines = [line for line in text.splitlines() if not line.startswith("#")]
    for stanza in re.split(r"\n\s*\n", "\n".join(lines)):
        if not stanza.strip():
            continue
        fields = {name.lower(): value.split() for name, value in re.findall(r"^([^\s:]+):((?:.*)(?:\n[ \t].*)*)", stanza, re.M)}
        if (fields.get("enabled") or ["yes"])[0].lower() in NO:
            continue
        if not all(fields.get(name) for name in ("types", "uris", "suites")):
            raise Unread(f"{path}: a source without its type, address or suite")
        if "deb" in fields["types"]:
            for uri in fields["uris"]:
                for suite in fields["suites"]:
                    yield uri, suite, fields.get("components", []), unsigned({name: value[0] for name, value in fields.items() if value})


def place(uri):
    """The archive's host and its path there, or for a source that has no host, its method (cdrom:, file:). Never a password."""
    try:
        parts = urlsplit(uri)
        return (parts.hostname, parts.path.strip("/")) if parts.hostname else (f"{uri.split(':')[0]}:", "")
    except ValueError:
        return "an address that can't be read", ""


def sources(machine):
    """Every enabled source of binary packages, from apt's files and from apt itself: {(host, path, suite): components}, and those whose signature apt doesn't ask for."""
    found, trusted = {}, set()
    files = ["/etc/apt/sources.list"] + [f"/etc/apt/sources.list.d/{name}" for name in machine.names("/etc/apt/sources.list.d") if re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*\.(list|sources)", name)]
    for path in files:
        for uri, suite, components, without in (deb822 if path.endswith(".sources") else one_line)(path, machine.text(path) or ""):
            found.setdefault((*place(uri), suite), set()).update(components)
            if without:
                trusted.add((*place(uri), suite))
    for line in machine.run("apt-get", "indextargets", "--format", "$(SITE)|$(RELEASE)|$(COMPONENT)", "Created-By: Packages").splitlines():
        uri, suite, component = line.split("|")
        found.setdefault((*place(uri), suite), set()).update({component} - {""})
    return found, trusted


def package_sources(machine, baseline):
    apt = baseline["apt"]
    allowed = {(name, path, suite): set(apt["components"]) for name in apt["hosts"] for path in apt["paths"] for suite in apt["suites"]}
    allowed |= {(vendor["host"], vendor["path"], vendor["suite"]): set(vendor["components"]) for vendor in apt["vendor_repositories"]}
    known = {(name, path) for name, path, _ in allowed}
    found, trusted = sources(machine)
    for (name, path, suite), components in sorted(found.items()):
        at = f"{name}/{path}" if name in {known_host for known_host, _ in known} and (name, path) not in known else name
        if (name, path, suite) not in allowed:
            yield f"source {suite} from {at}"
            continue
        if components - allowed[name, path, suite]:
            yield f"source {suite} {' '.join(sorted(components - allowed[name, path, suite]))} from {at}"
        if (name, path, suite) in trusted:
            yield f"source {suite} from {at} needs no signature"
    if not any(suite.endswith("-security") and "main" in components for (_, _, suite), components in found.items()):
        yield "no source of security updates"


# The rest, which only a baseline with system: asks


def release(machine, system):
    said = dict(re.findall(r'^(ID|VERSION_ID)="?([^"\n]*)"?$', machine.text("/etc/os-release") or "", re.M))
    if [said.get("ID"), said.get("VERSION_ID")] != [system["distribution"], system["version_id"]]:
        yield f"the system is {said.get('ID', 'unknown')} {said.get('VERSION_ID', '')}".rstrip()


def packages(machine, system):
    installed = set(re.findall(r"^installed (\S+)$", machine.run("dpkg-query", "-W", "-f=${db:Status-Status} ${Package}\\n"), re.M))
    if "snapd" in installed:
        yield "snapd installed"
    snaps = sorted({name.rsplit("_", 1)[0] for name in machine.names("/var/lib/snapd/snaps") if name.endswith(".snap")})
    if snaps:
        yield f"snaps installed: {' '.join(snaps)}"
    if system["kernel"] not in installed:
        yield f"{system['kernel']} not installed"
    hwe = sorted(name for name in installed if re.match(r"linux-.*-hwe-", name))
    if hwe:
        yield f"HWE kernel installed: {' '.join(hwe)}"
    if "unattended-upgrades" not in installed:
        yield "unattended-upgrades not installed"


NEEDRESTART = "/etc/needrestart/needrestart.conf"
DROP_INS = "/etc/needrestart/conf.d"
HOOK = "/etc/apt/apt.conf.d/99needrestart"


def explicit_mode(path, text):
    """The mode a file sets, or None. The files are Perl: a line that sets it in any other way than the plain one is unread, never guessed."""
    mode = None
    for number, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("#") or not re.search(r"%\s*nrconf|@\s*nrconf|\$nrconf\s*\{\s*(['\"]?)(restart\1\s*\}|[^\w'\"])", line):
            continue
        found = re.fullmatch(r"\$nrconf\{\s*(['\"]?)restart\1\s*\}\s*=\s*(['\"])([ail])\2\s*;\s*(#.*)?", line)
        if not found:
            raise Unread(f"needrestart's mode in {path} line {number}")
        mode = found[3]
    return mode


def needrestart_mode(machine):
    """The mode needrestart runs in after an upgrade: what its settings say, else what its apt hook does, else its default."""
    main = machine.text(NEEDRESTART)
    if main is None:
        return "nothing: it isn't installed"
    mode = explicit_mode(NEEDRESTART, main)
    if any(DROP_INS in line and not line.lstrip().startswith("#") for line in main.splitlines()):
        for name in machine.names(DROP_INS):
            if name.endswith(".conf") and not name.startswith("."):
                mode = explicit_mode(f"{DROP_INS}/{name}", machine.text(f"{DROP_INS}/{name}") or "") or mode
    if mode:
        return mode
    hook = re.sub(r"^\s*(//|#).*$", "", machine.text(HOOK) or "", flags=re.M)
    asked = re.findall(r"apt-pinvoke\s+-m\s*(\w+)", hook)
    return f"{asked[-1]}, from its apt hook" if asked else "i, its default"


def needrestart(machine, system):
    mode = needrestart_mode(machine)
    if mode != system["needrestart_mode"]:
        yield f"needrestart's mode is {mode}"


def pro(machine, system):
    """The Pro client's status file, as fleet-security reads it. "pro status" may ask Canonical's server."""
    path = "/var/lib/ubuntu-advantage/status.json"
    text = machine.text(path)
    if text is None:
        yield f"no {path}, so whether Ubuntu Pro is attached isn't known"
        return
    try:
        attached = json.loads(text)["attached"]
    except (ValueError, KeyError, TypeError):
        raise Unread(path) from None
    if attached is not False:
        yield "Ubuntu Pro attached"


def runs(interval):
    """Whether an APT::Periodic interval makes its job run."""
    found = re.fullmatch(r"(\d+)[smhd]?", interval)
    return interval.lower() == "always" or bool(found and int(found[1]) > 0)


def automatic_updates(machine, system):
    settings = re.findall(r'^(\S+) "(.*)";$', machine.run("apt-config", "dump"), re.M)
    periodic = dict(settings)
    if not (periodic.get("APT::Periodic::Enable", "1") != "0" and all(runs(periodic.get(f"APT::Periodic::{name}", "0")) for name in ("Update-Package-Lists", "Unattended-Upgrade"))):
        yield "automatic updates are off in apt's settings"
    for timer in ("apt-daily.timer", "apt-daily-upgrade.timer"):
        state = [machine.run("systemctl", ask, timer, allowed=range(256)).strip() for ask in ("is-enabled", "is-active")]
        if state != ["enabled", "active"]:
            yield f"{timer} is {' and '.join(each or 'unknown' for each in state)}"

    wanted = system["automatic_updates"]
    names = {"${distro_id}": wanted["origin"], "${distro_codename}": wanted["suites"][-1]}
    suites = set()
    for setting, value in settings:
        if setting not in ("Unattended-Upgrade::Allowed-Origins::", "Unattended-Upgrade::Origins-Pattern::"):
            continue
        plain = value
        for name, meaning in names.items():
            plain = plain.replace(name, meaning)
        if setting.endswith("Allowed-Origins::"):
            origin, _, suite = plain.partition(":")
        else:
            pattern = dict(part.strip().partition("=")[::2] for part in plain.split(","))
            origin = pattern.get("origin", pattern.get("o"))
            suite = pattern.get("archive", pattern.get("suite", pattern.get("a", "")))
        if origin == wanted["origin"] and suite in wanted["suites"]:
            suites.add(suite)
        else:
            yield f"automatic updates from {plain}"
    for suite in wanted["suites"]:
        if suite not in suites:
            yield f"no automatic updates from {suite}"


def swap(machine, system):
    active = [line.split()[0] for line in (machine.text("/proc/swaps") or "").splitlines()[1:]]
    listed = [line.split()[0] for line in (machine.text("/etc/fstab") or "").splitlines() if not line.startswith("#") and len(line.split()) > 2 and line.split()[2] == "swap"]
    left = ["/swap.img"] if "swap.img" in machine.names("/") else []
    others = sorted(set(active + listed + left) - {system["swap"]})
    if others:
        yield f"swap on {' '.join(others)}"
    if system["swap"] not in active:
        yield f"{system['swap']} isn't in use"


def apparmor(machine, system):
    if (machine.text("/sys/module/apparmor/parameters/enabled") or "").strip() != "Y":
        yield "AppArmor is off in the kernel"
    state = machine.run("systemctl", "is-enabled", "apparmor.service", allowed=range(256)).strip()
    if state != "enabled":
        yield f"apparmor.service is {state or 'unknown'}"


def differences(machine, baseline):
    """Every difference. One that can't be read stops only its own check."""
    checks = [(package_sources, baseline)]
    if "system" in baseline:
        checks += [(check, baseline["system"]) for check in (release, packages, needrestart, pro, automatic_updates, swap, apparmor)]
    # The short ones first: they fit in the reason whatever the sources are.
    for check, expected in checks[1:] + checks[:1]:
        try:
            yield from check(machine, expected)
        except Unread as error:
            yield f"couldn't read {error}"


def told(found):
    """On one line that fits. Names on the machine may hold anything, so only plain characters are kept."""
    found = [re.sub(r"[^ -~]|[\"\\]", "?", each) for each in found]
    for count in range(len(found), 0, -1):
        more = f"; and {len(found) - count} more" if count < len(found) else ""
        line = "; ".join(found[:count]) + more
        if len(line) <= LONGEST:
            return line
    return found[0][:LONGEST] if found else "ok"


def main(path):
    found = list(differences(Machine(), json.loads(Path(path).read_text())))
    print(told(found))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
