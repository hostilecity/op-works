#!/usr/bin/env python3
"""Gives this server another hostname, and keeps it through cloud-init's next boots (INSTANCE-RENAME, FR-2.3): run once by
ansible/hostname.yml, never installed. The method is the hand test's of 2026-12-22 (tf-config/test-rename/guest.sh).

    opw-hostname.py --name shop-1 --fqdn shop-1-vm.example.net --old-names web-1 --old-fqdns web-1-vm.example.net

The old names are every one it had since its hostname was last changed, with commas between them.

cloud-init leaves a hostname that was changed, but writes /etc/hosts again on each boot, with the name its user data has,
and that user data wins over /etc/cloud/cloud.cfg.d. So a file there takes the two modules that write them out of its list.
Its instance-id stays: another would make it treat the server as a new one, with new SSH host keys.

It checks its own result, on Debian and Ubuntu alike, and says in one line what isn't right. Run again, it does what is
left. Prints "changed" or "unchanged".
"""
import argparse
import glob
import os
import re
import subprocess
import sys
import tempfile

KEEPS = "etc/cloud/cloud.cfg.d/99-opw-hostname.cfg"
WRITES_NAMES = {"update_hostname", "update_etc_hosts"}
HEADER = "# Written by the op-works console when this instance was renamed (INSTANCE-RENAME): cloud-init keeps the names it has.\n"


class Failed(Exception):
    pass


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def write(path, text):
    """Whole or not at all, with the mode it had (0644 when new). Whether it wrote."""
    mode = 0o644
    if os.path.exists(path):
        if read(path) == text:
            return False
        mode = os.stat(path).st_mode & 0o7777
    fd, temporary = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".opw-hostname.")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)
        os.fchmod(f.fileno(), mode)
        f.flush()
        os.fsync(f.fileno())
    os.rename(temporary, path)
    return True


def module_name(module):
    return module[0] if isinstance(module, list) else module


def init_modules(root):
    """cloud_init_modules as cloud-init reads it: the last of its files that sets it. None without cloud-init."""
    main = os.path.join(root, "etc/cloud/cloud.cfg")
    if not os.path.exists(main):
        return None
    import yaml  # cloud-init needs it, so it is there

    found = None
    for path in [main, *sorted(glob.glob(os.path.join(root, "etc/cloud/cloud.cfg.d/*.cfg")))]:
        try:
            settings = yaml.safe_load(read(path))
        except yaml.YAMLError:
            continue  # cloud-init passes over one it can't read too
        if isinstance(settings, dict) and settings.get("cloud_init_modules") is not None:
            found = settings["cloud_init_modules"]
    if not isinstance(found, list) or not found or not all(isinstance(module_name(m), str) for m in found if m):
        raise Failed("cloud-init's list of modules (cloud_init_modules in /etc/cloud) isn't one this knows, so it would write the old name again")
    return found


def keep_names(root):
    """cloud-init no longer writes the hostname or /etc/hosts. Whether that changed anything."""
    modules = init_modules(root)
    if modules is None:
        return False
    import yaml

    kept = [m for m in modules if module_name(m) not in WRITES_NAMES]
    return write(os.path.join(root, KEEPS), HEADER + yaml.safe_dump({"preserve_hostname": True, "cloud_init_modules": kept}, default_flow_style=None))


def whole(name):
    """The name by itself, never inside a longer one: web-1, but not web-10 or old-web-1.example.net."""
    return re.compile(r"(?<![A-Za-z0-9._-])%s(?![A-Za-z0-9._-])" % re.escape(name))


def hosts(text, names, name, fqdn):
    """/etc/hosts with each old name replaced, and the server's own name in it."""
    lines = []
    for line in text.splitlines():
        given, mark, comment = line.partition("#")
        for old, new in names:
            given = whole(old).sub(new, given)
        lines.append(given + mark + comment)
    if not any(name in line.partition("#")[0].split()[1:] for line in lines):
        lines.append("127.0.1.1 %s" % " ".join(dict.fromkeys([fqdn, name])))
    return "\n".join(lines) + "\n"


def run(*argv):
    return subprocess.run(argv, capture_output=True, text=True, timeout=60)


def current():
    return run("hostname").stdout.strip()


def listed(names):
    return [name for name in names.split(",") if name]


def rename(root, args):
    was = current()
    # Every name it had: the one the console knew, and the one it calls itself, as a server from before the console may.
    old_names, old_fqdns = listed(args.old_names), listed(args.old_fqdns)
    names = [(old, args.fqdn) for old in old_fqdns if old != args.fqdn]
    names += [(old, args.name) for old in dict.fromkeys([*old_names, was]) if old not in ("", "localhost", args.name, args.fqdn, *old_fqdns)]
    changed = keep_names(root)
    path = os.path.join(root, "etc/hosts")
    changed = write(path, hosts(read(path) if os.path.exists(path) else "", names, args.name, args.fqdn)) or changed
    if was != args.name or not own_file(root, args.name):
        done = run("hostnamectl", "set-hostname", args.name)
        if done.returncode != 0:
            raise Failed("hostnamectl couldn't set the hostname: %s" % (done.stderr.strip() or "no reason given"))
        changed = True
    return changed


def own_file(root, name):
    path = os.path.join(root, "etc/hostname")
    return os.path.exists(path) and read(path).strip() == name


def check(root, args):
    """What a server renamed right has, now and after a restart."""
    if current() != args.name:
        raise Failed("the hostname is %s, not %s" % (current() or "empty", args.name))
    if not own_file(root, args.name):
        raise Failed("/etc/hostname doesn't say %s, so a restart would bring another name back" % args.name)
    left = [old for old in dict.fromkeys([*listed(args.old_names), *listed(args.old_fqdns)]) if old not in (args.name, args.fqdn)
            and any(whole(old).search(line.partition("#")[0]) for line in read(os.path.join(root, "etc/hosts")).splitlines())]
    if left:
        raise Failed("/etc/hosts still has %s" % " and ".join(left))
    if args.name not in run("getent", "hosts", args.name).stdout.split():
        raise Failed("the server doesn't resolve its own name, %s" % args.name)
    said = run("sudo", "-n", "true").stderr.strip()
    if "unable to resolve host" in said:
        raise Failed("sudo says: %s" % said.splitlines()[0])
    writing = sorted(WRITES_NAMES & {module_name(m) for m in init_modules(root) or []})
    if writing:
        raise Failed("cloud-init would still run %s at the next start, and write the old name again" % " and ".join(writing))


def main(argv, root="/"):
    parser = argparse.ArgumentParser()
    for option in ("--name", "--fqdn", "--old-names", "--old-fqdns"):
        parser.add_argument(option, required=True)
    args = parser.parse_args(argv)
    try:
        changed = rename(root, args)
        check(root, args)
    except (Failed, OSError, subprocess.SubprocessError) as e:
        print(str(e), file=sys.stderr)
        return 1
    print("changed" if changed else "unchanged")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
