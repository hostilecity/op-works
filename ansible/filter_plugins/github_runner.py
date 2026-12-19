"""The GitHub runner's multi-runner logic (RUNNER-REGISTRATION-SCOPE, FR-4.1): one install registers a count of runners to
one target, an organization or one repository, each with its own folder, registration and systemd unit, named
<instance>-1, <instance>-2 and so on. Used by roles/github_runner, runner_read.yml and runner_restart.yml, and tested by
tests/test_github_runner.py. Nothing here reads a file a job can write: units come from systemd's list, and what each
runner was registered with from root's own records."""
import base64
import re

# org:<login> or repo:<owner>/<name>, as the console writes them (ServiceCatalog's runner_target, inventory.py).
TARGET = re.compile(r"\A(?:org:(?P<org>[A-Za-z0-9][A-Za-z0-9-]{0,38})|repo:(?P<repo>[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}))\Z")
INSTANCE = re.compile(r"\A[a-z][a-z0-9-]{0,61}[a-z0-9]\Z")
# The most runners one install registers (the catalog entry's max for runners).
MAX_RUNNERS = 20


def target_ok(target):
    """Whether target is org:<login> or repo:<owner>/<name>."""
    return isinstance(target, str) and TARGET.match(target) is not None


def runner_url(target):
    """The URL config.sh registers to: the organization's, or the repository's."""
    match = TARGET.match(target or "")
    if not match:
        raise ValueError(f"not a runner target: {target!r}")
    return f"https://github.com/{match['org'] or match['repo']}"


def runner_names(instance, count):
    """The install's runner names, <instance>-1 to <instance>-<count>."""
    count = int(count)
    if not INSTANCE.match(instance or "") or not 1 <= count <= MAX_RUNNERS:
        raise ValueError(f"no runner names for {instance!r} x {count!r}")
    return [f"{instance}-{n}" for n in range(1, count + 1)]


def runner_number(name):
    """A runner's number, the n of <instance>-<n>."""
    return int(name.rsplit("-", 1)[1])


def runner_unit(name):
    """The systemd unit the role writes for a runner."""
    return f"actions.runner.{name}.service"


def runner_units(lines, instance):
    """From `systemctl list-unit-files` lines: {'ours': {name: unit}} for the units the role writes for this instance's
    runners (actions.runner.<instance>-<n>.service, strictly), and {'others': [unit]} for any other actions.runner.*
    unit, such as one svc.sh installed by hand, which the role refuses and the read reports."""
    ours = re.compile(r"\Aactions[.]runner[.](?P<name>" + re.escape(instance) + r"-[1-9][0-9]?)[.]service\Z")
    found = {"ours": {}, "others": []}
    for line in lines or []:
        unit = line.split()[0] if line.split() else ""
        if not unit.startswith("actions.runner."):
            continue
        match = ours.match(unit)
        if match and runner_number(match["name"]) <= MAX_RUNNERS:
            found["ours"][match["name"]] = unit
        else:
            found["others"].append(unit)
    found["ours"] = dict(sorted(found["ours"].items(), key=lambda item: runner_number(item[0])))
    return found


def runner_record(target, labels):
    """What root records a runner was registered with, compared on every run."""
    if not target_ok(target):
        raise ValueError(f"not a runner target: {target!r}")
    return f"target: {target}\nlabels: {','.join(labels)}\n"


def runner_action(registered, recorded, wanted):
    """What a run does to one runner: keep it, register it (it has no registration), or reregister it (registered with
    another target or other labels, or with no record of what it was registered with: removed from GitHub first)."""
    if not registered:
        return "register"
    return "keep" if recorded == wanted else "reregister"


def runner_actions(names, registered, records, wanted):
    """{name: action} for each runner, from which are registered and root's records as slurp read them (each result's
    item, and its base64 content, absent when there is no record)."""
    found = {result.get("item"): base64.b64decode(result["content"]).decode() for result in records or [] if result.get("content") is not None}
    return {name: runner_action(name in registered, found.get(name), wanted) for name in names}


def runners_to_remove(installed, names):
    """The runners installed (a unit or a record) that the count no longer has, highest-numbered first."""
    return sorted(set(installed) - set(names), key=runner_number, reverse=True)


class FilterModule:
    def filters(self):
        return {
            "github_runner_target_ok": target_ok,
            "github_runner_url": runner_url,
            "github_runner_names": runner_names,
            "github_runner_number": runner_number,
            "github_runner_unit": runner_unit,
            "github_runner_units": runner_units,
            "github_runner_record": runner_record,
            "github_runner_action": runner_action,
            "github_runner_actions": runner_actions,
            "github_runner_to_remove": runners_to_remove,
        }
