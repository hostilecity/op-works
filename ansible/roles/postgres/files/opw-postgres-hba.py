"""Who may sign in to PostgreSQL over the network (POSTGRES-LISTEN), in its pg_hba.conf.

    python3 -I -c <this> open|undo|done|close /opt/postgres/data/pgdata postgres [--check]

open: the superuser is refused from anywhere but inside the container, by lines before the first one that lets others in from
outside. Then every line for outside must ask for a password by scram-sha-256, or refuse: one that doesn't, or that this can't
read, stops it with nothing written, so the port is never published over it. The file as it was stays beside it until PostgreSQL has said that
it can read the new one: undo puts it back, unless the new one was edited since, and done lets it go. close: those lines go, and nothing else.

Says "changed", "same", or "later" for a cluster that isn't there yet: the image makes the file when it first starts."""
import os
import re
import stat
import sys

NAME = "pg_hba.conf"
BEFORE = f".{NAME}.op-works-before"
BEGIN = "# op-works: other instances may connect, the superuser may not."
END = "# op-works: end"
INSIDE = ("127.0.0.1/32", "::1/128")
ASKS, REFUSES = "scram-sha-256", "reject"


class Refused(Exception):
    pass


def block(superuser):
    return [BEGIN, f"host all {superuser} all reject", f"host replication {superuser} all reject", END]


def without(lines):
    """The lines without the ones this wrote."""
    if BEGIN not in lines and END not in lines:
        return lines
    if lines.count(BEGIN) != 1 or lines.count(END) != 1 or lines.index(END) - lines.index(BEGIN) != 3:
        raise Refused("op-works' own lines in it were changed by hand: put them back, or take them all out")
    return lines[:lines.index(BEGIN)] + lines[lines.index(END) + 1:]


def method(line, number):
    """How a line lets in from outside: its method, or None for one that doesn't."""
    words = re.findall(r'(?:"[^"]*"|[^\s"])+', re.sub(r",\s+", ",", re.sub(r'^((?:"[^"]*"|[^"#])*)#.*$', r"\1", line)))
    if not words or words[0] == "local":
        return None
    if words[0] not in ("host", "hostssl", "hostnossl", "hostgssenc", "hostnogssenc") or line.endswith("\\") or len(words) < 5:
        raise Refused(f"its line {number} can't be read here: {line.strip()[:80]}")
    if words[3] in INSIDE:
        return None
    return words[5] if re.fullmatch(r"[\d.]+|[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*", words[3]) and len(words) > 5 else words[4]  # a mask of its own


def opened(text, superuser):
    lines = without(text.split("\n"))
    outside = [(at, how) for at, how in ((at, method(line, at + 1)) for at, line in enumerate(lines)) if how]
    for at, how in outside:
        if how not in (ASKS, REFUSES):
            raise Refused(f"it lets in from outside with {how}, not {ASKS}: {lines[at].strip()[:80]}")
    if not any(how == ASKS for _, how in outside):
        raise Refused(f"no line of it lets anyone in from outside with {ASKS}")
    first = outside[0][0]
    return "\n".join(lines[:first] + block(superuser) + lines[first:])


def gone(folder, name):
    try:
        os.unlink(name, dir_fd=folder)
    except FileNotFoundError:
        pass


def write(folder, text, was, name=NAME):
    """In its place, whole, with the owner and mode it had. The folder is the container's to change, so no link in it is followed."""
    new = f".{NAME}.op-works"
    gone(folder, new)  # what a run that was cut off left
    handle = os.open(new, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    with os.fdopen(handle, "w", encoding="utf-8", errors="surrogateescape", newline="") as file:
        file.write(text)
        file.flush()
        os.fchown(handle, was.st_uid, was.st_gid)
        os.fchmod(handle, stat.S_IMODE(was.st_mode))
        os.fsync(handle)
    os.rename(new, name, src_dir_fd=folder, dst_dir_fd=folder)
    os.fsync(folder)


def ours(before, text, superuser):
    """Whether the file is still as this wrote it, from the one kept. Another edit since, as after a run that was cut off, is its owner's."""
    try:
        return opened(before, superuser) == text
    except Refused:
        return False


def undo(folder, text, superuser):
    try:
        handle = os.open(BEFORE, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder)
    except FileNotFoundError:
        return "same"  # this changed nothing
    with os.fdopen(handle, encoding="utf-8", errors="surrogateescape", newline="") as file:
        before = file.read()
    if not ours(before, text, superuser):
        gone(folder, BEFORE)
        return "left"
    os.rename(BEFORE, NAME, src_dir_fd=folder, dst_dir_fd=folder)
    os.fsync(folder)
    return "undone"


def main(step, place, superuser, *flags):
    try:
        folder = os.open(place, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        handle = os.open(NAME, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder)
    except FileNotFoundError:
        return "later"
    except OSError:
        if step == "close":
            return "same"  # never one that this opened
        raise
    with os.fdopen(handle, encoding="utf-8", errors="surrogateescape", newline="") as file:
        was = os.fstat(handle)
        if not stat.S_ISREG(was.st_mode):
            raise Refused("it isn't a file")
        text = file.read()
    if step == "undo":
        return undo(folder, text, superuser)
    if step in ("done", "close") and "--check" not in flags:
        gone(folder, BEFORE)
    if step == "done":
        return "done"
    after = {"open": lambda: opened(text, superuser), "close": lambda: "\n".join(without(text.split("\n")))}[step]()
    if after == text:
        return "same"
    if "--check" not in flags:
        if step == "open":
            write(folder, text, was, BEFORE)
        write(folder, after, was)
    return "changed"


if __name__ == "__main__":
    try:
        print(main(*sys.argv[1:]))
    except (Refused, OSError) as why:
        sys.exit(f"{sys.argv[2]}/{NAME}: {why}")
