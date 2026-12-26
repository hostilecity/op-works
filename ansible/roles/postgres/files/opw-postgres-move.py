#!/usr/bin/env python3
"""Move PostgreSQL's data directory from one disk to another on the same instance (MOUNT-MOVE, FR-7.3).

Run as root by postgres_move.yml:

    opw-postgres-move check   <json>   whether it can move, changing nothing
    opw-postgres-move copy    <json>   the first copy, while PostgreSQL runs
    opw-postgres-move move    <json>   stops it, copies the rest, checks the copy, switches and starts it
    opw-postgres-move copies           lists the old copies there are, changing nothing
    opw-postgres-move cancel  <json>   drops a first copy that won't be used
    opw-postgres-move recover          ends a move that was cut off. systemd runs it, and it may be run by hand
    opw-postgres-move retry            the same, from the unit that tries again until it has ended
    opw-postgres-move discard <json>   deletes the old copy that one move kept

<json>: {"id": the change's number, "from" and "to": data directories, "from_volume" and "to_volume": the volume each is on,
or null for the system disk, "compose": the folder of PostgreSQL's compose files, "unit": Docker's drop-in while the data is
on "to", or null, "stays": whether nothing is to be copied or stopped}. discard takes those of the move that kept it.

"stays" is a cancel's: the data is in "to" already, as far as is known, and only main is to be put right. When it isn't, as
when the move that was cut off has ended by itself since, copy and move do nothing and say "elsewhere". move also drops the
first copy that the cancelled move left, or says as "left" what it couldn't drop.

The rule: until the new place is accepted, everything goes back to the old one; from then on, everything goes forward.
Accepted means that PostgreSQL answered for every database from there, before anything that uses it was started, so nothing
has been written only there. Until then it runs held (HOLD): it takes no connections over the network, so that nothing that
starts meanwhile, as a deploy does, can write what going back would lose; it archives no WAL, as the old place would then archive other WAL
under the same names, which pgBackRest refuses from there on, and it never starts by itself. The journal says which side of that a move is on, and is on disk before each thing it is about.

What a move keeps: the old data directory, as <from>.moved-<id>. It never deletes it. What it is copying is <to>.moving-<id>
until the switch, and only that is ever deleted. The postgres role takes neither for a live cluster.

`move` runs in a transient systemd unit, so it goes on when the worker or its connection dies. When the unit is killed its
ExecStopPost runs `recover`. A move that still isn't ended then, or that the machine's stop cut off, is ended by a unit of
its own (BOOT_UNIT): it starts then, and at each boot, and tries again every 30 seconds.

A volume may be mounted late, or not at all. What is on it is never taken for gone: PostgreSQL starts from the old place
without the new one's volume, and the journal stays until the copy there is deleted.

How long PostgreSQL is stopped goes with what is written during the move, not with how much there is: every byte is compared
while it runs, and only the files that changed since are compared again once it has stopped.

Prints one JSON object and keeps it in RESULT: {"state": ready, copied, moved, back, cancelled, discarded, nothing or
refused, ...}. check and move list every old copy there is, as "copies"."""
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time

FOLDER = "/var/lib/op-works/postgres-move"
SELF = "/usr/local/sbin/opw-postgres-move"
HOLD = f"{FOLDER}/hold.json"
CHANGED = f"{FOLDER}/changed"
UNIT = "opw-postgres-move.service"
BOOT_UNIT = "opw-postgres-move-recover.service"
DROPIN = "/etc/systemd/system/docker.service.d/opw-postgres-volume.conf"
CONTAINER = "postgres"
TRIAL = "opw-postgres-move-trial"
INSIDE = "/var/lib/postgresql/data"
TIMERS = ("op-works-backup.timer", "op-works-backup-full.timer", "op-works-backup-diff.timer")
BACKUPS = ("op-works-backup.service", "op-works-backup-full.service", "op-works-backup-diff.service")
DATA_DIR = re.compile(r"\A(?:/opt/postgres/data|/srv/[a-z](?:[a-z0-9-]{0,10}[a-z0-9])?/postgresql/\d{1,3})\Z")
GIGABYTE = 1024 ** 3
STOP_SECONDS = 300  # a shutdown writes everything out first
READY_SECONDS = 300
BACKUP_SECONDS = 1800
PASSING_SECONDS = 600  # for a container that removes itself when it ends, as a backup's
CHANGED_MARGIN = 120  # a file's times are the clock's, which may be set a little meanwhile

BOOT_TEXT = f"""# Written by the console's PostgreSQL move (MOUNT-MOVE), and removed by it: ends a move that was cut off.
[Unit]
Description=End a PostgreSQL move that was cut off
After=docker.service local-fs.target
Wants=docker.service
ConditionPathExists={FOLDER}/journal.json

[Service]
Type=oneshot
ExecStart={SELF} retry
Restart=on-failure
RestartSec=30

[Install]
WantedBy=multi-user.target
"""


class Refused(Exception):
    """Why it doesn't move, as a sentence without its full stop."""


class Machine:
    """Everything the move does to the instance, so that its test can cut it off at any of them."""

    def run(self, argv, timeout=120):
        try:
            return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, check=False)
        except subprocess.TimeoutExpired:
            return subprocess.CompletedProcess(argv, 124, "", "timed out")
        except OSError as error:
            return subprocess.CompletedProcess(argv, 127, "", str(error))

    def watch(self, argv, timeout, heard):
        """run() for rsync's progress: heard gets each number of bytes it says it has copied."""
        try:
            with subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as tool:
                late = threading.Timer(timeout, tool.kill)
                late.start()
                errors = []
                reader = threading.Thread(target=lambda: errors.append(tool.stderr.read()))
                reader.start()
                try:
                    for line in tool.stdout:  # text mode reads its \r as an end of line
                        if match := re.match(r"\s*([0-9,.]+)\s+\d+%", line):
                            heard(int(re.sub(r"\D", "", match[1])))
                finally:
                    late.cancel()
                    reader.join()
            return subprocess.CompletedProcess(argv, tool.returncode, "", errors[0] if errors else "")
        except OSError as error:
            return subprocess.CompletedProcess(argv, 127, "", str(error))

    def show(self, path, text):
        """For who watches: lost at a restart, and no harm done."""
        with open(path + ".opw-new", "w", encoding="utf-8") as handle:
            handle.write(text)
        os.rename(path + ".opw-new", path)

    def sync(self, path):
        fd = os.open(path, os.O_RDONLY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)

    def rename(self, source, target):
        os.rename(source, target)
        for folder in {os.path.dirname(source), os.path.dirname(target)}:
            self.sync(folder)

    def write(self, path, text, mode=0o600):
        """Whole or not at all, and on disk when it returns. A file that is there keeps its owner and mode."""
        os.makedirs(os.path.dirname(path), mode=0o755, exist_ok=True)
        temporary = path + ".opw-new"
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            try:
                was = os.stat(path)
                os.fchown(fd, was.st_uid, was.st_gid)
                os.fchmod(fd, was.st_mode & 0o7777)
            except FileNotFoundError:
                os.fchmod(fd, mode)
            handle.write(text)
            handle.flush()
            os.fsync(fd)
        os.rename(temporary, path)
        self.sync(os.path.dirname(path))

    def remove(self, path):
        try:
            os.remove(path)
        except FileNotFoundError:
            return
        self.sync(os.path.dirname(path))

    def make_folder(self, path, mode):
        if not os.path.isdir(path):
            os.makedirs(path)
            os.chmod(path, mode)

    def delete_tree(self, path):
        if os.path.lexists(path):
            shutil.rmtree(path)

    def sleep(self, seconds):
        time.sleep(seconds)

    def clock(self):
        """The time, and how long the machine is up, which tells whether the time was set in between."""
        return {"time": time.time(), "up": time.clock_gettime(time.CLOCK_BOOTTIME), "boot": read("/proc/sys/kernel/random/boot_id")}

    def free(self, path):
        found = os.statvfs(path)
        return found.f_bavail * found.f_frsize


def read(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except OSError:
        return None


def said(done):
    lines = (done.stderr or done.stdout or "").strip().splitlines()
    return lines[-1][:300] if lines else f"exit status {done.returncode}"


def names(found):
    return ", ".join(found)


def called(container):
    return container["Name"].lstrip("/")


def image_of(container):
    return ((container.get("Config") or {}).get("Image") or "").split("@")[0]


def role_of(container):
    """What a deploy replaces a container by: Kamal's or compose's labels, or None."""
    labels = (container.get("Config") or {}).get("Labels") or {}
    if labels.get("service"):
        return tuple(labels.get(key) for key in ("service", "role", "destination"))
    if labels.get("com.docker.compose.service"):
        return tuple(labels.get(f"com.docker.compose.{key}") for key in ("project", "service"))
    return None


class Move:
    superuser = "postgres"

    def __init__(self, machine, root=""):
        self.on = machine
        self.root = root  # its test's folder
        self.journal_path = f"{root}{FOLDER}/journal.json"
        self.result_path = f"{root}{FOLDER}/result.json"
        self.progress_path = f"{root}{FOLDER}/progress.json"
        self.shown = 0
        self.retrying = False

    # The journal ---------------------------------------------------------------------------------------------------------

    def journal(self):
        text = read(self.journal_path)
        return json.loads(text) if text else None

    def note(self, journal, **values):
        journal.update(values)
        self.on.write(self.journal_path, json.dumps(journal))

    def progress(self, doing, copied=None, of=None):
        """What it does now, which the play prints while it waits: copying, stopping, finishing or starting."""
        if copied is not None and copied < (of or 0) and time.monotonic() - self.shown < 5:
            return
        self.shown = time.monotonic()
        self.on.show(self.progress_path, json.dumps({"doing": doing, **({"copied": min(copied, of), "of": of} if copied is not None else {})}))

    # The instance --------------------------------------------------------------------------------------------------------

    def at(self, path):
        return self.root + path

    def must(self, what, argv, timeout=120, fine=(0,)):
        done = self.on.run(argv, timeout=timeout)
        if done.returncode not in fine:
            raise Refused(f"{what} ({said(done)})")
        return done

    def inspect(self, name):
        done = self.on.run(["docker", "inspect", "--type", "container", name])
        return json.loads(done.stdout)[0] if done.returncode == 0 else None

    def postgres(self):
        found = self.inspect(CONTAINER)
        if not found:
            raise Refused("PostgreSQL's container isn't there")
        return found

    @staticmethod
    def running(container):
        return bool(((container or {}).get("State") or {}).get("Running"))

    @staticmethod
    def exit_code(container):
        return ((container or {}).get("State") or {}).get("ExitCode")

    def bound(self, container):
        """The data directory a container was made with."""
        source = next((m.get("Source") or "" for m in (container or {}).get("Mounts") or [] if m.get("Destination") == INSIDE), "")
        return source[len(self.root):] or None

    def compose_path(self, plan):
        return self.at(f"{plan['compose']}/postgres.yml")

    @staticmethod
    def deployed(text):
        """The data directory the compose file binds, as the postgres role writes it, or None."""
        found = re.findall(r"^( *)- type: bind\n\1  source: (\S+)\n\1  target: " + re.escape(INSIDE) + r"$", text or "", re.M)
        return found[0][1] if len(found) == 1 else None

    def compose(self, plan, *what, held=False):
        argv = ["docker", "compose", "--project-name", "postgres", "--project-directory", self.at(plan["compose"])]
        for name in ("postgres.yml", "postgres.pgbackrest.yml"):
            if name == "postgres.yml" or os.path.exists(self.at(f"{plan['compose']}/{name}")):
                argv += ["--file", self.at(f"{plan['compose']}/{name}")]
        if held:
            argv += ["--file", self.at(HOLD)]
        return self.on.run([*argv, *what], timeout=STOP_SECONDS + 600)

    def psql(self, container, database, sql):
        return self.on.run(["docker", "exec", "--user", "postgres", "--env", f"PGDATABASE={database}", container, "psql", "--no-psqlrc", "--tuples-only",
                            "--no-align", "--set=ON_ERROR_STOP=1", f"--username={self.superuser}", f"--command={sql}"])

    def databases(self, container):
        """Every database that takes connections, each connected to and its catalog read; or Refused."""
        listed = self.psql(container, "postgres", "SELECT datname FROM pg_database WHERE datallowconn ORDER BY datname")
        if listed.returncode != 0:
            raise Refused(f"PostgreSQL doesn't answer ({said(listed)})")
        found = [name for name in listed.stdout.splitlines() if name]
        for name in found:
            answer = self.psql(container, name, "SELECT count(*) > 0 FROM pg_catalog.pg_class")
            if answer.returncode != 0 or answer.stdout.strip() != "t":
                raise Refused(f"database {name} doesn't answer ({said(answer)})")
        return found

    def wait_ready(self, container):
        for _ in range(READY_SECONDS // 2):
            if self.on.run(["docker", "exec", "--user", "postgres", container, "pg_isready", "--quiet"]).returncode == 0:
                return
            if not self.running(self.inspect(container)):
                logs = self.on.run(["docker", "logs", "--tail", "3", container])
                raise Refused(f"PostgreSQL stopped again as it started ({' '.join((logs.stderr or logs.stdout or 'no log').split())[:300]})")
            self.on.sleep(2)
        raise Refused(f"PostgreSQL didn't take connections within {READY_SECONDS // 60} minutes")

    def containers(self, *options):
        listed = self.must("couldn't list the containers", ["docker", "ps", "--quiet", "--no-trunc", *options]).stdout.split()
        return [one for one in (self.inspect(i) for i in listed) if one]

    def users(self, postgres):
        """The running containers on a network of PostgreSQL's: what may use it. Not the proxy, which only passes on."""
        networks = set((postgres.get("NetworkSettings") or {}).get("Networks") or {}) - {"host", "none"}
        found = []
        for one in self.containers():
            if not self.running(one):  # `docker ps` may still list one for a moment after its stop returned
                continue
            image = image_of(one).rsplit("/", 1)[-1].split(":")[0]
            if called(one) not in (CONTAINER, TRIAL) and image != "kamal-proxy" and networks & set((one.get("NetworkSettings") or {}).get("Networks") or {}):
                found.append(one)
        return sorted(found, key=called)

    @staticmethod
    def passing(users):
        """Those that docker run --rm started: stopped, they are gone, and what they did is cut short. Each with its image."""
        return [f"{called(one)} ({image_of(one)})" for one in users if (one.get("HostConfig") or {}).get("AutoRemove")]

    @staticmethod
    def staying(users):
        return [called(one) for one in users if not (one.get("HostConfig") or {}).get("AutoRemove")]

    def wait_for_passing(self):
        """Before anything stops, so that refusing costs nothing. Returns what is then left to stop."""
        waited = 0
        while passing := self.passing(self.users(self.postgres())):
            if waited >= PASSING_SECONDS:
                raise Refused(f"{names(passing)} still runs, and is gone if it is stopped: it may be a backup. Nothing was stopped. Try again once it has ended")
            self.progress("waiting")
            self.on.sleep(10)
            waited += 10
        return [one for one in self.users(self.postgres()) if called(one) in self.staying([one])]

    # Whether it can move -------------------------------------------------------------------------------------------------

    @staticmethod
    def checked(plan):
        if not isinstance(plan.get("id"), int) or not all(DATA_DIR.match(str(plan.get(key))) for key in ("from", "to")) or plan["from"] == plan["to"]:
            raise Refused("the move isn't from one of PostgreSQL's places to another")
        for key in ("from", "to"):
            volume = plan.get(f"{key}_volume")
            if not plan[key].startswith(f"/srv/{volume}/" if volume else "/opt/"):
                raise Refused(f"{plan[key]} isn't on {volume or 'the system disk'}")
        return dict(plan, staging=f"{plan['to']}.moving-{plan['id']}", old=f"{plan['from']}.moved-{plan['id']}")

    def is_mounted(self, volume):
        return not volume or self.on.run(["findmnt", "-rn", "-S", f"LABEL=opw-{volume}", "--mountpoint", f"/srv/{volume}"]).returncode == 0

    def whole(self, path):
        """Never PostgreSQL started where its data isn't: it would make an empty one there."""
        if not os.path.isfile(f"{self.at(path)}/pgdata/PG_VERSION"):
            raise Refused(f"{path} doesn't hold PostgreSQL's data")

    def mounted(self, volume):
        if not self.is_mounted(volume):
            raise Refused(f"/srv/{volume} isn't mounted from its volume: run the instance's volumes step first")

    def size(self, path):
        done = self.must(f"couldn't measure {path}", ["du", "--summarize", "--block-size=1", self.at(path)], timeout=1800, fine=(0, 1))  # 1: a file went meanwhile
        return int((done.stdout.split() or ["0"])[0])

    def look(self, plan):
        """What `check` reports. Refused says why it can't move."""
        where = self.deployed(read(self.compose_path(plan)))
        if where == plan["to"] and os.path.exists(f"{self.at(plan['to'])}/pgdata/PG_VERSION"):
            return {"state": "moved", "old": plan["old"] if os.path.isdir(self.at(plan["old"])) else None}
        if where != plan["from"]:
            raise Refused(f"PostgreSQL's compose file binds {where or 'no data directory that can be read'}, not {plan['from']}")
        self.mounted(plan.get("from_volume"))
        self.mounted(plan.get("to_volume"))
        source, target = self.at(plan["from"]), self.at(plan["to"])
        if os.path.islink(source) or os.path.ismount(source) or not os.path.isfile(f"{source}/pgdata/PG_VERSION"):
            raise Refused(f"{plan['from']} isn't a plain data directory of PostgreSQL's")
        tablespaces = f"{source}/pgdata/pg_tblspc"
        if os.path.isdir(tablespaces) and os.listdir(tablespaces):
            raise Refused("PostgreSQL has a tablespace of its own, which a move would leave behind")
        if os.path.islink(target) or (os.path.lexists(target) and (not os.path.isdir(target) or os.listdir(target))):
            raise Refused(f"{plan['to']} holds something already: move it aside first")
        if os.path.lexists(self.at(plan["old"])):
            raise Refused(f"{plan['old']} is there already")
        postgres = self.postgres()
        if not self.running(postgres):
            raise Refused("PostgreSQL isn't running: start it first")
        if self.bound(postgres) != plan["from"]:
            raise Refused(f"the running PostgreSQL uses {self.bound(postgres)}, not {plan['from']}")
        databases = self.databases(CONTAINER)
        users = self.users(postgres)
        size = self.size(plan["from"])
        have = self.size(plan["staging"]) if os.path.isdir(self.at(plan["staging"])) else 0
        needed = max(size - have, 0) + size // 10 + GIGABYTE
        place = target
        while not os.path.isdir(place):
            place = os.path.dirname(place)
        free = self.on.free(place)
        if free < needed:
            raise Refused(f"Not enough free disk on {plan.get('to_volume') or 'the system disk'}: PostgreSQL's data is {size / GIGABYTE:.1f} GB, "
                          f"and a move needs {needed / GIGABYTE:.1f} GB free there. It has {free / GIGABYTE:.1f} GB")
        return {"state": "ready", "bytes": size, "free": free, "needed": needed, "databases": databases, "stops": self.staying(users), "waits_for": self.passing(users)}

    def kept(self):
        """Every old copy that is there, whichever move kept it and whether or not anyone was told."""
        found = []
        places = [self.at("/opt/postgres")] + [os.path.join(self.at("/srv"), name, "postgresql") for name in (sorted(os.listdir(self.at("/srv"))) if os.path.isdir(self.at("/srv")) else [])]
        for folder in places:
            for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
                path = os.path.join(folder, name)[len(self.root):]
                match = re.fullmatch(r"(.+)\.moved-(\d+)", path)
                if match and DATA_DIR.match(match[1]) and os.path.isdir(self.at(path)) and not os.path.islink(self.at(path)):
                    found.append({"id": int(match[2]), "path": path, "bytes": self.size(path), "kept_at": int(os.lstat(self.at(path)).st_ctime)})  # its rename
        return found

    # The copy ------------------------------------------------------------------------------------------------------------

    def rsync(self, plan, *options, gently=False, fine=(0,)):
        argv = [*(["nice", "-n", "10", "ionice", "-c", "3"] if gently else []), "rsync", "-aHAX", "--numeric-ids", *options, self.at(plan["from"]) + "/", self.at(plan["staging"]) + "/"]
        return self.must("the copy failed", argv, timeout=6 * 3600, fine=fine)

    def first_rsync(self, plan, size):
        """Gently, saying how far it is. 24: files that went while it was copying."""
        argv = ["nice", "-n", "10", "ionice", "-c", "3", "rsync", "-aHAX", "--numeric-ids", "--delete", "--info=progress2", "--no-inc-recursive",
                self.at(plan["from"]) + "/", self.at(plan["staging"]) + "/"]
        self.progress("copying", 0, size)
        done = self.on.watch(argv, 6 * 3600, lambda copied: self.progress("copying", copied, size))
        if done.returncode not in (0, 24):
            raise Refused(f"the copy failed ({said(done)})")
        self.progress("copying", size, size)

    def compare_running(self, plan):
        """Every byte of both, while PostgreSQL runs, copying what differs. Returns when it began and what it copied: those,
        and what changes from then on, are all that is left to compare once it has stopped."""
        self.progress("comparing")
        began = self.on.clock()
        copied = self.rsync(plan, "--checksum", "--out-format=%n", gently=True, fine=(0, 24)).stdout.splitlines()
        self.write_out(plan)
        return dict(began, copied=[name for name in copied if name and not name.endswith("/")])

    def changed(self, journal):
        """The files to compare again once PostgreSQL has stopped, or None for all: when it can't be told by their times."""
        was, now = journal.get("compared"), self.on.clock()
        if not was or was["boot"] != now["boot"] or abs((now["time"] - was["time"]) - (now["up"] - was["up"])) > CHANGED_MARGIN / 2 or any("\\#" in name for name in was["copied"]):
            return None
        source = self.at(journal["from"])
        found = {name for name in was["copied"] if os.path.lexists(os.path.join(source, name))}
        for folder, _, files in os.walk(source):
            for name in files:
                path = os.path.join(folder, name)
                if os.lstat(path).st_ctime >= was["time"] - CHANGED_MARGIN:
                    found.add(os.path.relpath(path, source))
        return sorted(found)

    def leftovers(self, plan):
        """What earlier moves were copying: never a live cluster, and of no use to anyone."""
        for place in (plan["from"], plan["to"]):
            parent, base = os.path.split(self.at(place))
            for name in os.listdir(parent) if os.path.isdir(parent) else []:
                if re.fullmatch(re.escape(base) + r"\.moving-\d+", name):
                    self.on.delete_tree(os.path.join(parent, name))

    def drop_unused(self, plan):
        """What the move that a cancel ends had copied before it was cut off: beside its target, by the name a first copy has
        until it is accepted, and used by nothing. Returns those that are still there. The next move drops them too."""
        if not self.is_mounted(plan.get("from_volume")):
            return [f"{plan['from']}.moving-*, as {plan['from_volume']} isn't mounted"]
        journal, left = self.journal(), []
        parent, base = os.path.split(self.at(plan["from"]))
        for name in sorted(os.listdir(parent)) if os.path.isdir(parent) else []:
            path = os.path.join(parent, name)
            if not re.fullmatch(re.escape(base) + r"\.moving-\d+", name):
                continue
            try:
                if os.path.islink(path) or not os.path.isdir(path) or self.user_of(path):
                    raise OSError
                self.on.delete_tree(path)
            except OSError:
                left.append(path[len(self.root):])
        # Its journal is that of a move that isn't finished, which holds what would remove an old copy.
        if journal and journal["phase"] in ("copying", "copied") and journal["to"] == plan["from"] and not left:
            self.on.remove(self.journal_path)
        return left

    def user_of(self, path):
        """The first container, running or not, with something of path's in it, or None."""
        return next((one["Name"].lstrip("/") for one in self.containers("--all") if any(f"{m.get('Source') or ''}/".startswith(f"{path}/") for m in one.get("Mounts") or [])), None)

    def copy(self, plan):
        found = self.look(plan)
        if found["state"] == "moved":
            return found
        if plan.get("stays"):
            return self.elsewhere(plan, found)
        self.leftovers(plan)
        self.note(dict(plan), phase="copying")
        try:
            self.on.make_folder(os.path.dirname(self.at(plan["to"])), 0o755)
            self.on.make_folder(self.at(plan["staging"]), 0o700)
            self.first_rsync(plan, found["bytes"])
            compared = self.compare_running(plan)
        except (Refused, OSError):
            self.cancel()
            raise
        self.note(dict(plan), phase="copied", compared=compared)
        return dict(found, state="copied")

    @staticmethod
    def elsewhere(plan, found):
        return dict(found, state="elsewhere", why=f"PostgreSQL's data is in {plan['from']}, as the move that was cut off has ended by itself")

    def cancel(self, plan=None):
        """Drops the first copy, or only that of plan's move. PostgreSQL never stopped for it."""
        journal = self.journal()
        if journal and journal["phase"] in ("copying", "copied") and (not plan or journal["id"] == plan["id"]):
            self.on.delete_tree(self.at(journal["staging"]))
            self.on.remove(self.journal_path)
        elif plan and not (journal and journal["id"] == plan["id"]):
            self.mounted(plan.get("to_volume"))
            self.on.delete_tree(self.at(plan["staging"]))
        return {"state": "cancelled"}

    # The switch ----------------------------------------------------------------------------------------------------------

    def move(self, plan):
        self.recover()
        journal = self.journal()
        mine = journal and all(journal.get(key) == plan[key] for key in ("id", "from", "to"))
        found = self.look(plan) if mine else self.copy(plan)
        if found["state"] == "moved" and plan.get("stays"):
            return dict(found, left=self.drop_unused(plan))
        if found["state"] in ("moved", "elsewhere"):
            return found
        if plan.get("stays"):
            return self.elsewhere(plan, found)
        if mine:  # what changed since the first copy, so that less is left for the stop
            self.progress("comparing")
            self.rsync(plan, "--delete", gently=True, fine=(0, 24))
        users = self.wait_for_passing()
        stops = [called(one) for one in users]
        postgres = self.postgres()
        journal = dict(plan, bytes=found["bytes"], databases=self.databases(CONTAINER), stopped=stops, ids=[one["Id"] for one in users], compared=self.journal()["compared"], compose_text=read(self.compose_path(plan)),
                       there=self.must("couldn't list the containers", ["docker", "ps", "--all", "--quiet", "--no-trunc"]).stdout.split(),
                       command=(postgres.get("Config") or {}).get("Cmd") or ["postgres"],
                       timers=[t for t in TIMERS if self.on.run(["systemctl", "is-active", "--quiet", t]).returncode == 0])
        self.watch_boot()
        # Before the first thing it stops, so that whatever cuts it off from here on is undone.
        self.note(journal, phase="stopping", since=int(time.time()))
        try:
            self.progress("stopping")
            self.stop(journal)
            self.progress("finishing")
            self.finish_copy(journal)
            self.try_copy(journal)
            self.progress("starting")
            self.note(journal, phase="switching")
            self.switch(journal)
        except (Refused, OSError) as why:
            try:
                self.back(journal)
            except (Refused, OSError) as worse:
                raise Refused(f"{why}. Then {worse}") from why
            raise Refused(f"{why}. PostgreSQL runs from {plan['from']} again, as before") from why
        self.note(journal, phase="accepted")
        return self.forward(journal)

    def stop(self, journal):
        for timer in journal["timers"]:
            self.must(f"couldn't stop {timer}", ["systemctl", "stop", timer])
        waited = 0
        while any(self.on.run(["systemctl", "show", "--property=ActiveState", "--value", unit]).stdout.strip() in ("active", "activating") for unit in BACKUPS):
            if waited >= BACKUP_SECONDS:
                raise Refused("a backup is still running")
            self.on.sleep(10)
            waited += 10
        # Said before it is asked: Docker goes on with a stop when this is killed, and may end it after `back` started it again.
        self.note(journal, asked=["users"])
        for _ in range(3):
            for name in journal["stopped"]:
                self.must(f"couldn't stop {name}", ["docker", "stop", "--time", "30", name])
            late = self.users(self.postgres())
            if not late or any(one["Id"] not in journal["ids"] for one in late):
                break
        # One that wasn't there is a deploy or a job under way: it goes on, and so does PostgreSQL.
        if new := [called(one) for one in late if one["Id"] not in journal["ids"]]:
            raise Refused(f"{names(new)} started as the move began: a deploy, perhaps. Try again once that is done")
        if late:
            raise Refused(f"{names([called(one) for one in late])} starts again each time it is stopped")
        self.note(journal, asked=["users", "postgres"])
        self.must("couldn't stop PostgreSQL", ["docker", "stop", "--time", str(STOP_SECONDS), CONTAINER], timeout=STOP_SECONDS + 60)
        now = self.inspect(CONTAINER)
        if self.running(now) or self.exit_code(now) != 0 or os.path.exists(f"{self.at(journal['from'])}/pgdata/postmaster.pid"):
            raise Refused("PostgreSQL didn't shut down cleanly")

    def write_out(self, journal):
        self.must("the copy couldn't be written out", ["sync", "--file-system", self.at(journal["staging"])], timeout=3600)

    def finish_copy(self, journal):
        # Without modify-window, rsync takes two times in one second for the same, and leaves out what was written in it.
        self.rsync(journal, "--delete", "--modify-window=-1")
        changed = self.changed(journal)
        only = []
        if changed is not None:
            self.on.write(self.at(CHANGED), "\0".join(changed))
            only = ["--from0", f"--files-from={self.at(CHANGED)}"]
        for last in (False, True):
            if changed == []:
                break
            # Every byte of both is read. What differs all the same is copied by its content, once.
            differs = self.rsync(journal, *only, "--checksum", "--dry-run", "--itemize-changes").stdout.strip()
            if not differs:
                break
            if last:
                raise Refused(f"the copy isn't the same as the data ({differs.splitlines()[0][:200]})")
            self.rsync(journal, *only, "--checksum")
        self.write_out(journal)

    def try_copy(self, journal):
        """PostgreSQL on the copy, apart from everything, answers for every database it had. With no command it archives
        nothing, and counts no failure: what it marks for archiving waits for the real one."""
        postgres = self.postgres()
        command = (postgres.get("Config") or {}).get("Cmd") or ["postgres"]
        self.on.run(["docker", "rm", "--force", TRIAL])
        self.must("couldn't start PostgreSQL on the copy",
                  ["docker", "run", "--detach", "--name", TRIAL, "--network", "none", "--env", f"PGDATA={INSIDE}/pgdata",
                   "--mount", f"type=bind,source={self.at(journal['staging'])},target={INSIDE}", postgres["Image"],
                   *command, "-c", "archive_command=", "-c", "listen_addresses="], timeout=300)
        self.wait_ready(TRIAL)
        found = self.databases(TRIAL)
        if found != journal["databases"]:
            raise Refused(f"the copy has other databases ({names(found)})")
        self.must("PostgreSQL on the copy didn't stop", ["docker", "stop", "--time", str(STOP_SECONDS), TRIAL], timeout=STOP_SECONDS + 60)
        if self.exit_code(self.inspect(TRIAL)) != 0:
            raise Refused("PostgreSQL on the copy didn't shut down cleanly")
        self.must("couldn't remove the trial container", ["docker", "rm", "--force", TRIAL])
        self.write_out(journal)

    def switch(self, journal):
        source, target = self.at(journal["from"]), self.at(journal["to"])
        text = journal["compose_text"].replace(f"  source: {journal['from']}\n", f"  source: {journal['to']}\n")
        if self.deployed(text) != journal["to"]:
            raise Refused("PostgreSQL's compose file isn't as its role writes it")
        if os.path.isdir(target):
            os.rmdir(target)  # empty, as look() saw
        self.on.rename(source, self.at(journal["old"]))
        self.on.rename(self.at(journal["staging"]), target)
        self.on.write(self.compose_path(journal), text)
        held = [part.replace("$", "$$") for part in [*journal["command"], "-c", "archive_command=", "-c", "listen_addresses="]]  # compose reads a $ as a variable
        self.on.write(self.at(HOLD), json.dumps({"services": {CONTAINER: {"command": held, "restart": "no"}}}))
        started = self.compose(journal, "up", "--detach", CONTAINER, held=True)
        if started.returncode != 0:
            raise Refused(f"couldn't start PostgreSQL ({said(started)})")
        self.wait_ready(CONTAINER)
        if self.bound(self.inspect(CONTAINER)) != journal["to"] or self.databases(CONTAINER) != journal["databases"]:
            raise Refused(f"PostgreSQL on {journal['to']} isn't as it was")

    # After it ------------------------------------------------------------------------------------------------------------

    def start_docker(self):
        if self.on.run(["docker", "info", "--format", "{{.ServerVersion}}"]).returncode != 0:
            self.must("Docker doesn't start", ["systemctl", "start", "docker"], timeout=300)

    def back(self, journal):
        """To the old place, from anywhere before the new one was accepted. Each step may have been done already."""
        self.start_docker()
        self.on.run(["docker", "rm", "--force", TRIAL])
        self.mounted(journal.get("from_volume"))
        source, old = self.at(journal["from"]), self.at(journal["old"])
        # Again, for a stop that was asked for as this was killed: Docker ends it later, and it would end what is started now.
        if os.path.isdir(old) or "postgres" in journal.get("asked", []):
            self.on.run(["docker", "stop", "--time", str(STOP_SECONDS), CONTAINER], timeout=STOP_SECONDS + 60)
            if self.running(self.inspect(CONTAINER)):
                raise Refused("PostgreSQL couldn't be stopped")
        if os.path.isdir(old):
            self.on.rename(old, source)
        self.whole(journal["from"])
        if read(self.compose_path(journal)) != journal["compose_text"]:
            self.on.write(self.compose_path(journal), journal["compose_text"])
        started = self.compose(journal, "up", "--detach", CONTAINER)
        if started.returncode != 0:
            raise Refused(f"PostgreSQL couldn't be started again from {journal['from']} ({said(started)}). Its data is there, whole")
        self.wait_ready(CONTAINER)
        result = {"state": "back", **self.start_again(journal, stop_first="asked" in journal)}
        self.note(journal, phase="back")
        if not self.is_mounted(journal.get("to_volume")):
            return dict(result, copy_on=journal["to_volume"])
        self.drop_copy(journal)
        return result

    def drop_copy(self, journal):
        """What a move that went back had copied, which may have the live name. PostgreSQL runs from the old place."""
        self.mounted(journal.get("to_volume"))
        target, staging = self.at(journal["to"]), self.at(journal["staging"])
        if os.path.isdir(target) and os.listdir(target) and not os.path.isdir(staging):
            if self.deployed(read(self.compose_path(journal))) != journal["from"] or self.bound(self.inspect(CONTAINER)) != journal["from"]:
                raise Refused(f"PostgreSQL isn't on {journal['from']}, so what is at {journal['to']} stays")
            self.on.rename(target, staging)
        self.on.delete_tree(staging)
        self.end()

    def forward(self, journal):
        """The rest of a move whose new place was accepted. Each step may have been done already."""
        self.start_docker()
        self.mounted(journal.get("to_volume"))
        self.whole(journal["to"])
        # As its role runs it, no longer held. Nothing uses it yet.
        started = self.compose(journal, "up", "--detach", "--timeout", str(STOP_SECONDS), CONTAINER)
        if started.returncode != 0:
            raise Refused(f"PostgreSQL couldn't be started from {journal['to']} ({said(started)}). Its data is there, whole")
        self.wait_ready(CONTAINER)
        # Docker waits at boot for the volume its data is on now, and no longer for the one it was on.
        if journal.get("unit"):
            self.on.write(self.at(DROPIN), journal["unit"], 0o644)
        else:
            self.on.remove(self.at(DROPIN))
        self.must("systemd couldn't read its units again", ["systemctl", "daemon-reload"])
        again = self.start_again(journal)
        self.end()
        return {"state": "moved", "old": journal["old"], "bytes": journal["bytes"], "seconds": max(int(time.time()) - journal["since"], 0), **again}

    def start_again(self, journal, stop_first=False):
        """What it stopped. Not a container that went meanwhile, nor one that a deploy replaced meanwhile, so that never two
        run. What didn't start never undoes a move. Says all of it."""
        came = [one for one in self.users(self.postgres()) if one["Id"] not in journal["there"]]
        new = {role_of(one): called(one) for one in came if role_of(one)}
        left, replaced = [], []
        for name in reversed(journal["stopped"]):
            if stop_first:
                self.on.run(["docker", "stop", "--time", "30", name])
            found = self.inspect(name)
            if found and role_of(found) in new:
                replaced.append(name)
            elif found and self.on.run(["docker", "start", name]).returncode != 0:
                left.append(name)
        left += [timer for timer in journal["timers"] if self.on.run(["systemctl", "start", timer]).returncode != 0]
        return {"not_started": left, **({"came": [called(one) for one in came]} if came else {}), **({"replaced": replaced} if replaced else {})}

    def watch_boot(self):
        self.on.write(self.at(f"/etc/systemd/system/{BOOT_UNIT}"), BOOT_TEXT, 0o644)
        self.must("systemd couldn't read its units again", ["systemctl", "daemon-reload"])
        self.must("couldn't have the next boot end a move that is cut off", ["systemctl", "enable", BOOT_UNIT])

    def end(self):
        self.on.remove(self.at(HOLD))
        self.on.remove(self.at(CHANGED))
        self.on.remove(self.journal_path)
        self.leave_boot()

    def unended(self):
        journal = self.journal()
        return bool(journal) and journal["phase"] not in ("copying", "copied")

    def later(self):
        """What ends a move that this couldn't, starting now and trying again until it has."""
        if self.unended() and not self.retrying:
            self.on.run(["systemctl", "start", "--no-block", BOOT_UNIT])

    def leave_boot(self):
        if not self.retrying:  # it may be waiting to try again
            self.on.run(["systemctl", "stop", "--no-block", BOOT_UNIT])
        self.on.run(["systemctl", "disable", BOOT_UNIT])
        self.on.remove(self.at(f"/etc/systemd/system/{BOOT_UNIT}"))
        self.on.run(["systemctl", "daemon-reload"])

    def recover(self):
        journal = self.journal()
        if not journal or journal["phase"] == "copied":
            if os.path.exists(self.at(f"/etc/systemd/system/{BOOT_UNIT}")):  # cut off as it wrote it, or took it away
                self.leave_boot()
            return {"state": "nothing"}
        # What it says may not be on disk yet, when the script was killed as it wrote it. Before anything goes on from there: a
        # power cut would send an accepted move back, without what was written in the new place meanwhile.
        self.on.sync(os.path.dirname(self.journal_path))
        if journal["phase"] == "copying":
            return self.cancel()
        if journal["phase"] == "back":
            self.drop_copy(journal)
            return {"state": "back", "not_started": []}
        return self.forward(journal) if journal["phase"] == "accepted" else self.back(journal)

    # An old copy ---------------------------------------------------------------------------------------------------------

    def runs_elsewhere(self, plan, old):
        """The only copy is never deleted: PostgreSQL runs from a place that is there, and every database answers."""
        where = self.deployed(read(self.compose_path(plan)))
        postgres = self.postgres()
        if not where or not DATA_DIR.match(where) or where == old or not self.running(postgres) or self.bound(postgres) != where:
            raise Refused("PostgreSQL doesn't run from another place, so its old copy stays")
        volume = re.match(r"/srv/([^/]+)/", where)
        self.mounted(volume and volume[1])
        self.whole(where)
        self.databases(CONTAINER)

    def discard(self, plan):
        if not isinstance(plan.get("id"), int) or not DATA_DIR.match(str(plan.get("from"))):
            raise Refused("that isn't a copy a move kept")
        if self.journal():
            raise Refused("a move isn't finished")
        self.mounted(plan.get("from_volume"))
        old = f"{plan['from']}.moved-{plan['id']}"
        self.runs_elsewhere(plan, old)
        if user := self.user_of(self.at(old)):
            raise Refused(f"{user} uses {old}")
        if os.path.islink(self.at(old)):
            raise Refused(f"{old} is a link")
        self.on.delete_tree(self.at(old))
        return {"state": "discarded", "old": old}


def do(move, command, plan):
    try:
        result = doing(move, command, plan)
    except (Refused, OSError):
        move.later()
        raise
    move.later()
    return result


def doing(move, command, plan):
    if command == "check":
        journal = move.journal()
        if journal and journal["phase"] not in ("copying", "copied"):
            raise Refused("an earlier move isn't finished on the instance: it is tried again every 30 seconds until it is. Wait a minute")
        if plan.get("stays") and move.on.run(["systemctl", "show", "--property=ActiveState", "--value", UNIT]).stdout.strip() not in ("inactive", "failed"):
            raise Refused("the move is still at work on the instance: try again once it has ended there")
        return dict(move.look(move.checked(plan)), copies=move.kept())
    if command == "copies":
        return {"state": "listed", "copies": move.kept()}
    if command == "copy":
        plan = move.checked(plan)
        move.recover()
        return move.copy(plan)
    if command == "move":
        return dict(move.move(move.checked(plan)), copies=move.kept())
    if command == "retry":
        move.retrying = True
        return move.recover()
    return move.cancel(move.checked(plan)) if command == "cancel" and plan else getattr(move, command)(*([plan] if command == "discard" else []))


def main(argv):
    if len(argv) < 2 or argv[1] not in ("check", "copy", "move", "cancel", "recover", "retry", "discard", "copies"):
        print(__doc__, file=sys.stderr)
        return 2
    move, command = Move(Machine()), argv[1]
    if command not in ("check", "copies"):
        os.makedirs(FOLDER, mode=0o700, exist_ok=True)
        lock = os.open(f"{FOLDER}/lock", os.O_WRONLY | os.O_CREAT, 0o600)  # held until this ends
        fcntl.flock(lock, fcntl.LOCK_EX)
    if command not in ("check", "copies", "recover", "retry"):
        move.on.remove(move.result_path)
        move.on.remove(move.progress_path)
    try:
        result = do(move, command, json.loads(argv[2]) if len(argv) > 2 else {})
    except (Refused, OSError) as why:
        result = {"state": "refused", "why": str(why)}
    text = json.dumps(result)
    if command not in ("check", "copies") and not (command in ("recover", "retry") and result["state"] in ("nothing", "refused")):
        move.on.write(move.result_path, text)
    print(text)
    return exit_status(move, command, result)


def exit_status(move, command, result):
    """The unit that tries again does so for as long as this fails: until nothing is left to do."""
    return 1 if command in ("recover", "retry") and (result["state"] == "refused" or move.unended()) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
