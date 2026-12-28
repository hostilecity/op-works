#!/usr/bin/env python3
"""Who may sign in to this instance over SSH (SSH-KEYS): puts the console's list of public keys in the admin user's
authorized_keys, and takes that back by itself unless the console signs in again with a new connection.

    put    reads {"user", "keys": [line], "removed": [fingerprint]} on stdin. Adds each key that is missing, as one plain line, and
           takes off every line with a removed one, with options too, in each file sshd reads. Every other line stays as it is.
           Before it changes anything it keeps the old files and sets the undo: in 2 minutes, and at the next start.
    keep   the console signed in anew and names the change (its token): the undo is called off.
    undo   puts the old files back, when a change is still waiting to be kept. systemd runs it.
    read   USER: only says every key the user can sign in with. It changes nothing, and needs nothing on the instance.

One file says that a change waits: pending.json, written before the change and removed by keep or undo, whichever takes the
lock first. The other then finds nothing to do. A key is told by its type and body, never by its comment. put, keep and read print
one line, OP_WORKS_SSH_KEYS {...}: whether it changed, the change's token, and every key the user can sign in with.
"""
import base64
import binascii
import contextlib
import fcntl
import hashlib
import json
import os
import pwd
import secrets
import stat
import subprocess
import sys
import time

STATE = "/var/lib/op-works/ssh-keys"
UNDO = "opw-ssh-keys-undo"
MARKER = "OP_WORKS_SSH_KEYS "
TYPES = ("ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa", "sk-ssh-ed25519@openssh.com",
         "sk-ecdsa-sha2-nistp256@openssh.com", "ssh-dss")


class Stop(Exception):
    """Nothing was changed, or it was put back: why, for the run's log."""


def run(*argv):
    return subprocess.run(argv, capture_output=True, text=True, check=False)


def key_of(line):
    """(type and body, comment, whether it has options) of a line, or None for one that holds no key."""
    rest = line.strip()
    if not rest or rest.startswith("#"):
        return None
    options = False
    if rest.split(None, 1)[0] not in TYPES:
        # Options come first: they end at the first space outside quotes.
        quoted = escaped = False
        for i, letter in enumerate(rest):
            if escaped:
                escaped = False
            elif letter == "\\" and quoted:
                escaped = True
            elif letter == '"':
                quoted = not quoted
            elif letter in " \t" and not quoted:
                break
        else:
            return None
        rest, options = rest[i:].strip(), True
    parts = rest.split(None, 2)
    if len(parts) < 2 or parts[0] not in TYPES:
        return None
    return f"{parts[0]} {parts[1]}", parts[2] if len(parts) > 2 else "", options


def fingerprint(key):
    try:
        body = base64.b64decode(key.split()[1], validate=True)
    except (binascii.Error, ValueError):
        return None
    return "SHA256:" + base64.b64encode(hashlib.sha256(body).digest()).decode().rstrip("=")


def without(text, removed):
    """text without the lines that hold a removed key, whatever else is on them."""
    keys = ((line, key_of(line)) for line in text.splitlines(keepends=True))
    return "".join(line for line, key in keys if key is None or fingerprint(key[0]) not in removed)


def with_keys(text, wanted):
    """text with every wanted key on one plain line. A line with a wanted key and options makes way: it could be refused, or
    run something else. All other lines stay, in their order."""
    missing = {key_of(line)[0]: line for line in wanted}
    lines = []
    for line in text.splitlines():
        found = key_of(line)
        if found and found[0] in {key_of(w)[0] for w in wanted}:
            if found[2] or found[0] not in missing:
                continue
            del missing[found[0]]
        lines.append(line)
    return "".join(f"{line}\n" for line in [*lines, *missing.values()])


class Account:
    """The user's key files, as sshd reads them."""

    def __init__(self, user):
        try:
            self.entry = pwd.getpwnam(user)
        except KeyError:
            raise Stop(f"there is no user {user} here") from None
        self.folder = os.path.join(self.entry.pw_dir, ".ssh")
        self.path = os.path.join(self.folder, "authorized_keys")
        self.read_by_sshd = self.sshd_files(user)
        if self.path not in self.read_by_sshd:
            raise Stop(f"sshd doesn't read {self.path}: its AuthorizedKeysFile was changed")

    def sshd_files(self, user):
        said = run("/usr/sbin/sshd", "-T", "-C", f"user={user},host=localhost,addr=127.0.0.1")
        names = next((line.split()[1:] for line in said.stdout.splitlines() if line.startswith("authorizedkeysfile ")), None)
        if said.returncode or names is None:
            raise Stop(f"sshd's settings can't be read: {said.stderr.strip().splitlines()[-1:] or ['it said nothing']}")
        home = self.entry.pw_dir
        return [os.path.join(home, name.replace("%h", home).replace("%u", user).replace("%%", "%")) for name in names]

    def read(self, path=None):
        """The file's text, or None when there is none. Never through a link."""
        path = path or self.path
        try:
            found = os.lstat(path)
        except FileNotFoundError:
            return None
        except NotADirectoryError:
            raise Stop(f"{self.folder} isn't a folder") from None
        if not stat.S_ISREG(found.st_mode):
            raise Stop(f"{path} isn't a plain file")
        with open(path, encoding="utf-8", errors="surrogateescape") as file:
            return file.read()

    def write(self, text, mode=0o600):
        """Whole, then renamed over the old one, as the user's own."""
        uid, gid = self.entry.pw_uid, self.entry.pw_gid
        if not os.path.lexists(self.folder):
            os.mkdir(self.folder, 0o700)
            os.chown(self.folder, uid, gid)
        atomic(self.path, text, mode, uid, gid)

    def mode(self):
        try:
            return stat.S_IMODE(os.lstat(self.path).st_mode)
        except FileNotFoundError:
            return None

    def keys(self):
        """Every key that lets someone in as the user, from each file sshd reads."""
        found = {}
        for path in self.read_by_sshd:
            for line in (self.read(path) or "").splitlines():
                key = key_of(line)
                if key and fingerprint(key[0]):
                    found.setdefault(key[0], {"fingerprint": fingerprint(key[0]), "comment": printable(key[1])})
        return list(found.values())


def printable(text):
    return "".join(letter for letter in text if letter.isprintable())[:255]


def atomic(path, text, mode, uid=0, gid=0):
    temporary = f"{path}.{secrets.token_hex(6)}"
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as file:
            file.write(text)
            file.flush()
            os.fchown(file.fileno(), uid, gid)
            os.fchmod(file.fileno(), mode)
            os.fsync(file.fileno())
        os.rename(temporary, path)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(temporary)
        raise
    folder = os.open(os.path.dirname(path), os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(folder) # so a change never outlasts, over a power cut, the note that says how to undo it
    finally:
        os.close(folder)


def digest(text):
    return hashlib.sha256((text or "").encode("utf-8", "surrogateescape")).hexdigest()


def pending_file():
    return os.path.join(STATE, "pending.json")


def pending():
    try:
        with open(pending_file(), encoding="utf-8") as file:
            return json.load(file)
    except FileNotFoundError:
        return None


@contextlib.contextmanager
def locked():
    os.makedirs(STATE, 0o700, exist_ok=True)
    with open(os.path.join(STATE, "lock"), "w", encoding="utf-8") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def set_undo():
    """At the next start of the instance, and in 2 minutes. Refused unless systemd has both."""
    run("systemctl", "enable", f"{UNDO}.service")
    run("systemctl", "restart", f"{UNDO}.timer")
    if run("systemctl", "is-enabled", f"{UNDO}.service").returncode or run("systemctl", "is-active", f"{UNDO}.timer").returncode:
        call_off()
        raise Stop("systemd didn't take the undo, so nothing was changed")


def call_off():
    with contextlib.suppress(FileNotFoundError):
        os.unlink(pending_file())
    run("systemctl", "stop", f"{UNDO}.timer")
    run("systemctl", "disable", f"{UNDO}.service")


def put_back(change):
    account = Account.__new__(Account) # sshd's settings aren't needed, and mustn't stop it
    account.entry = pwd.getpwnam(change["user"])
    account.folder = os.path.join(account.entry.pw_dir, ".ssh")
    account.path = os.path.join(account.folder, "authorized_keys")
    now = account.read()
    if now is not None and digest(now) != change["written"]:
        atomic(os.path.join(STATE, f"replaced-{int(time.time())}"), now, 0o600) # someone edited it since: kept, not lost
    if change["before"] is None:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(account.path)
    else:
        account.write(base64.b64decode(change["before"]).decode("utf-8", "surrogateescape"), change["mode"])
    for path, was in change.get("others", {}).items():
        now = account.read(path)
        if digest(now) != was["written"]:
            atomic(os.path.join(STATE, f"replaced-{int(time.time())}-{os.path.basename(path)}"), now or "", 0o600)
        atomic(path, base64.b64decode(was["before"]).decode("utf-8", "surrogateescape"), was["mode"], was["uid"], was["gid"])
    call_off()


def others_without(account, removed):
    """The other files sshd reads that hold a removed key: {path: how it was, and the text without it}."""
    found = {}
    for path in account.read_by_sshd:
        text = account.read(path) if path != account.path else None
        if text is None or without(text, removed) == text:
            continue
        was = os.lstat(path)
        found[path] = {"before": base64.b64encode(text.encode("utf-8", "surrogateescape")).decode(), "mode": stat.S_IMODE(was.st_mode), "uid": was.st_uid,
                       "gid": was.st_gid, "written": digest(without(text, removed))}, text, without(text, removed)
    return found


def say(account, changed, token=None):
    print(MARKER + json.dumps({"changed": changed, "token": token, "keys": account.keys()}))


def put(asked):
    wanted = asked["keys"]
    if not wanted or any(key_of(line) is None or key_of(line)[2] or "\n" in line or fingerprint(line) is None for line in wanted):
        raise Stop("the list isn't one of plain public keys")
    removed = set(asked.get("removed", []))
    if removed & {fingerprint(line) for line in wanted}:
        raise Stop("a key can't be both added and taken off")
    with locked():
        if pending():
            put_back(pending()) # an earlier change nobody kept
        account = Account(asked["user"])
        before = account.read()
        after = with_keys(without(before or "", removed), wanted)
        others = others_without(account, removed)
        if after == before and not others:
            return say(account, False)
        token = secrets.token_hex(16)
        note = {"token": token, "user": asked["user"], "mode": account.mode(), "written": digest(after),
                "before": None if before is None else base64.b64encode(before.encode("utf-8", "surrogateescape")).decode(),
                "others": {path: was for path, (was, _, _) in others.items()}}
        atomic(pending_file(), json.dumps(note), 0o600)
        set_undo()
        if account.read() != before or any(account.read(path) != text for path, (_, text, _) in others.items()):
            call_off()
            raise Stop("authorized_keys changed at the same moment, so nothing was changed")
        account.write(after, account.mode() or 0o600)
        for path, (was, _, text) in others.items():
            atomic(path, text, was["mode"], was["uid"], was["gid"])
        return say(account, True, token)


def keep(token):
    with locked():
        change = pending()
        if change is None or change["token"] != token:
            raise Stop("the change was undone already")
        account = Account(change["user"])
        if digest(account.read()) != change["written"] or any(digest(account.read(path)) != was["written"] for path, was in change.get("others", {}).items()):
            raise Stop("authorized_keys isn't as it was written, so it is put back")
        call_off()
        return say(account, True, token)


def undo():
    with locked():
        change = pending()
        if change:
            put_back(change)
            print("The console didn't sign in again, so the keys are as they were.")


def read(user):
    if pending():
        raise Stop("a change of its keys is waiting to be kept")
    say(Account(user), False)


def main(argv):
    try:
        if argv == ["put"]:
            put(json.load(sys.stdin))
        elif argv == ["undo"]:
            undo()
        elif len(argv) == 2 and argv[0] == "keep":
            keep(argv[1])
        elif len(argv) == 2 and argv[0] == "read":
            read(argv[1])
        else:
            raise Stop("put, keep TOKEN, undo or read USER")
    except Stop as stop:
        print(stop, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
