"""Moving PostgreSQL's data directory (MOUNT-MOVE): opw-postgres-move against a stand-in for Docker, systemd and rsync, on
real folders. Cut off before and after each thing it does, and with each of its commands failing, an instance ends in one of
two states: as it was, or moved. tests/real_postgres_move.py does it with a real PostgreSQL."""
import importlib.util
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "roles/postgres/files/opw-postgres-move.py"
spec = importlib.util.spec_from_file_location("opw_postgres_move", SCRIPT)
script = importlib.util.module_from_spec(spec)
spec.loader.exec_module(script)

SYSTEM, VOLUME = "/opt/postgres/data", "/srv/data/postgresql/17"
COMPOSE = """version: "3.8"
services:
  postgres:
    container_name: postgres
    restart: unless-stopped
    volumes:
      - type: bind
        source: {}
        target: /var/lib/postgresql/data
      - type: bind
        source: /opt/postgres/.pgpass
        target: /run/pgpass
        read_only: true
"""
COMMAND = ["postgres", "-c", "archive_mode=on", "-c", "archive_command=archive %p"]
UNIT = "[Unit]\nRequiresMountsFor=/srv/data\n"


class Cut(BaseException):
    """The power goes, or the script is killed: nothing in the script may catch it."""


class Stand(script.Machine):
    """An instance: folders under root, containers and units in memory. cut: the thing it is cut off at, before or after it."""

    def __init__(self, root):
        self.root = str(root)
        self.cut = self.fail = None
        self.done, self.log, self.shown = 0, [], []
        self.docker = True
        self.gigabytes = 100
        self.mounted = {"data", "other"}
        self.databases = ["app", "postgres"]
        self.trial_databases = None
        self.breaks = set()  # a container that stops as it starts
        self.timers = {"op-works-backup.timer"}
        self.enabled = set()
        self.dirty = False
        self.vanish = False
        self.archives = []  # each place PostgreSQL ran from with its archiving on
        net = {"postgres_postgres_net": {}}
        self.containers = {
            "postgres": self.container("postgres", "postgres:17", dict(net, kamal={}), SYSTEM, Cmd=COMMAND),
            "web": self.container("web", "ghcr.io/example/web:1", net), "worker": self.container("worker", "ghcr.io/example/web:1", net),
            "kamal-proxy": self.container("kamal-proxy", "basecamp/kamal-proxy:v0.9", {"kamal": {}}), "other": self.container("other", "redis:8", {"other": {}})}

    def container(self, name, image, networks, data=None, **config):
        return {"Id": name, "Name": f"/{name}", "Image": f"sha256:{name}", "Config": {"Image": image, **config}, "State": {"Running": True, "ExitCode": 0},
                "HostConfig": {"RestartPolicy": {"Name": "unless-stopped"}}, "NetworkSettings": {"Networks": networks},
                "Mounts": [{"Source": self.root + data, "Destination": script.INSIDE}] if data else []}

    # Every side effect goes through here.
    def step(self, what, effect):
        self.done += 1
        self.log.append(what)
        if self.cut == (self.done, "before"):
            raise Cut(what)
        result = effect()
        if self.cut == (self.done, "after"):
            raise Cut(what)
        return result

    def rename(self, source, target):
        self.step(f"rename {source}", lambda: super(Stand, self).rename(source, target))

    def write(self, path, text, mode=0o600):
        self.step(f"write {path}", lambda: super(Stand, self).write(path, text, mode))

    def remove(self, path):
        self.step(f"remove {path}", lambda: super(Stand, self).remove(path))

    def make_folder(self, path, mode):
        self.step(f"mkdir {path}", lambda: super(Stand, self).make_folder(path, mode))

    def delete_tree(self, path):
        assert re.search(r"\.(?:moving|moved)-\d+$", path), path
        self.step(f"delete {path}", lambda: super(Stand, self).delete_tree(path))

    def show(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        super().show(path, text)
        self.shown.append(json.loads(text))

    def watch(self, argv, timeout, heard):
        heard(2)
        return self.run(argv, timeout)

    def sleep(self, seconds):
        pass

    def free(self, path):
        assert os.path.isdir(path), path
        return self.gigabytes * script.GIGABYTE

    def run(self, argv, timeout=120):
        def effect():
            if self.fail == self.done:
                return subprocess.CompletedProcess(argv, 1, "", "it failed")
            code, out = self.command(argv)
            return subprocess.CompletedProcess(argv, code, out, "" if code == 0 else "no")
        return self.step(" ".join(argv), effect)

    def data_of(self, name):
        return self.containers[name]["Mounts"][0]["Source"]

    def start(self, name):
        found = self.containers[name]
        if name == "postgres" and "archive_command=" not in found["Config"]["Cmd"]:
            self.archives.append(self.data_of(name).removeprefix(self.root))
        if found["Mounts"] and (name in self.breaks or not os.path.exists(f"{self.data_of(name)}/pgdata/PG_VERSION")):
            found["State"] = {"Running": False, "ExitCode": 1}
        else:
            found["State"]["Running"] = True
        return 0

    def stop(self, name):
        self.containers[name]["State"] = {"Running": False, "ExitCode": 137 if self.dirty and name == "postgres" else 0}
        return 0

    def command(self, argv):
        tool = argv[0]
        if tool == "nice":
            argv = argv[argv.index("rsync"):]
            tool = "rsync"
        if tool == "rsync":
            return self.rsync(argv)
        if tool in ("sync",):
            return 0, ""
        if tool == "du":
            return 0, f"{sum(f.stat().st_size for f in Path(argv[-1]).rglob('*') if f.is_file())}\t{argv[-1]}\n"
        if tool == "findmnt":
            return (0 if argv[3].removeprefix("LABEL=opw-") in self.mounted else 1), ""
        if tool == "systemctl":
            return self.systemctl(argv[1:])
        assert tool == "docker", argv
        if not self.docker:
            return 1, ""
        return self.docker_command(argv[1:])

    def rsync(self, argv):
        source, target = argv[-2], argv[-1]
        same = subprocess.run(["diff", "-r", source, target], capture_output=True, check=False).returncode == 0
        if "--dry-run" in argv:
            return 0, "" if same else ">fc........ pgdata/base/1\n"
        shutil.rmtree(target)
        shutil.copytree(source, target)
        return (24 if self.vanish and "--modify-window=-1" not in argv else 0), ""

    def systemctl(self, argv):
        what, unit = argv[0], argv[-1]
        if what == "is-active":
            return (0 if unit in self.timers else 3), ""
        if what == "show":
            return 0, "inactive\n"
        if what in ("start", "stop") and unit.endswith(".timer"):
            (self.timers.add if what == "start" else self.timers.discard)(unit)
        elif argv == ["start", "docker"]:
            self.docker = True
        elif what in ("enable", "disable"):
            (self.enabled.add if what == "enable" else self.enabled.discard)(unit)
        else:
            assert what == "daemon-reload", argv
        return 0, ""

    def docker_command(self, argv):
        what, name = argv[0], argv[-1]
        if what == "inspect":
            return (0, json.dumps([self.containers[name]])) if name in self.containers else (1, "")
        if what == "ps":
            return 0, "\n".join(n for n, c in self.containers.items() if "--all" in argv or c["State"]["Running"])
        if what == "info":
            return 0, "29"
        if what == "logs":
            return 0, "FATAL: could not read"
        if what in ("start", "stop"):
            return (getattr(self, what)(name), "") if name in self.containers else (1, "")
        if what == "rm":
            return (0 if self.containers.pop(name, None) else 1), ""
        if what == "run":
            source = re.search(r"source=([^,]+)", " ".join(argv))[1]
            self.containers[script.TRIAL] = self.container(script.TRIAL, "postgres:17", {}, source.removeprefix(self.root))
            self.containers[script.TRIAL]["HostConfig"]["RestartPolicy"]["Name"] = "no"
            Path(source, "pgdata/checkpoint").write_text("trial")  # it writes to the copy
            return self.start(script.TRIAL), ""
        if what == "compose":
            file = next(a for a in argv if a.endswith("/postgres.yml"))
            wants = script.Move.deployed(Path(file).read_text())
            now = self.containers["postgres"]
            held = [json.loads(Path(a).read_text())["services"]["postgres"] for a in argv if a.endswith("/hold.json")]
            made = held[0] if held else {"command": COMMAND, "restart": "unless-stopped"}
            if self.data_of("postgres") != self.root + wants or now["HostConfig"]["RestartPolicy"]["Name"] != made["restart"]:
                now["Mounts"][0]["Source"] = self.root + wants
                now["HostConfig"]["RestartPolicy"]["Name"] = made["restart"]
                now["Config"]["Cmd"] = made["command"]
                now["State"] = {"Running": False, "ExitCode": 0}
            return (self.start("postgres") if "--detach" in argv else 0), ""
        assert what == "exec", argv
        name = script.TRIAL if script.TRIAL in argv else "postgres"
        if not self.containers[name]["State"]["Running"]:
            return 1, ""
        if "pg_isready" in argv:
            return 0, ""
        return 0, "\n".join((self.trial_databases if name == script.TRIAL else None) or self.databases) if "datname" in argv[-1] else "t"

    # What a restart does: what was stopped by hand, or never starts by itself, stays down.
    def boot(self):
        self.cut = self.fail = None
        for name, found in self.containers.items():
            if found["State"]["Running"] and found["HostConfig"]["RestartPolicy"]["Name"] == "no":
                found["State"] = {"Running": False, "ExitCode": 0}
            elif found["State"]["Running"]:
                self.start(name)
        self.timers.add("op-works-backup.timer")


class MoveTest(unittest.TestCase):
    def setUp(self):
        self.fresh()

    def fresh(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.stand = Stand(self.root)
        self.at(f"{SYSTEM}/pgdata/base").mkdir(parents=True)
        self.at(f"{SYSTEM}/pgdata/PG_VERSION").write_text("17\n")
        self.at(f"{SYSTEM}/pgdata/base/1").write_text("rows")
        self.at("/srv/data").mkdir(parents=True)
        self.at("/home/engineer/docker-compose").mkdir(parents=True)
        self.at("/home/engineer/docker-compose/postgres.yml").write_text(COMPOSE.format(SYSTEM))
        self.move = script.Move(self.stand, str(self.root))

    def at(self, path):
        return self.root / path.lstrip("/")

    def plan(self, back=False, number=7, **more):
        there = {"from": SYSTEM, "to": VOLUME, "from_volume": None, "to_volume": "data", "unit": UNIT}
        if back:
            there = {"from": VOLUME, "to": SYSTEM, "from_volume": "data", "to_volume": None, "unit": None}
        return {"id": number, "compose": "/home/engineer/docker-compose", **there, **more}

    def do(self, command="move", plan=None):
        return script.do(self.move, command, plan or self.plan())

    def refused(self, *args, **kwargs):
        with self.assertRaises(script.Refused) as why:
            self.do(*args, **kwargs)
        return str(why.exception)

    def state(self):
        """Which of the two states the instance is in, everything about it checked."""
        text = self.at("/home/engineer/docker-compose/postgres.yml").read_text()
        where = script.Move.deployed(text)
        self.assertEqual(text, COMPOSE.format(where))
        postgres = self.stand.containers["postgres"]
        self.assertTrue(postgres["State"]["Running"], "PostgreSQL is down")
        self.assertEqual(postgres["Mounts"][0]["Source"], str(self.root) + where)
        self.assertEqual((postgres["HostConfig"]["RestartPolicy"]["Name"], postgres["Config"]["Cmd"]), ("unless-stopped", COMMAND))
        self.assertFalse(self.at(script.HOLD).exists())
        if where == SYSTEM:
            self.assertNotIn(VOLUME, self.stand.archives, "it archived WAL from the new place, and went back")
        self.assertEqual(self.at(f"{where}/pgdata/base/1").read_text(), "rows")
        self.assertNotIn(script.TRIAL, self.stand.containers)
        for name in ("web", "worker", "kamal-proxy", "other"):
            self.assertTrue(self.stand.containers[name]["State"]["Running"], f"{name} is down")
        self.assertEqual(self.stand.timers, {"op-works-backup.timer"})
        self.assertEqual(self.stand.enabled, set())
        self.assertFalse(self.at(f"/etc/systemd/system/{script.BOOT_UNIT}").exists())
        self.assertFalse(self.at(f"{VOLUME}.moving-7").exists())
        self.assertEqual(self.at(script.DROPIN).exists(), where == VOLUME)
        self.assertEqual(self.at(f"{SYSTEM}.moved-7").exists(), where == VOLUME)
        self.assertEqual(self.at(SYSTEM).exists(), where == SYSTEM)
        return {SYSTEM: "as it was", VOLUME: "moved"}[where]

    def test_moves_to_a_volume_and_back_keeping_each_old_copy(self):
        ready = self.do("check")
        self.assertEqual((ready["state"], ready["databases"], ready["stops"]), ("ready", ["app", "postgres"], ["web", "worker"]))
        self.assertEqual(self.do("copy")["state"], "copied")
        self.assertEqual(self.state_running(), SYSTEM)
        self.at(f"{SYSTEM}/pgdata/base/2").write_text("written while it was copied")
        result = self.do()
        self.assertEqual({k: v for k, v in result.items() if k not in ("seconds", "bytes")}, {"state": "moved", "old": f"{SYSTEM}.moved-7", "not_started": []})
        size = result["bytes"]
        self.assertEqual(self.stand.shown[0], {"doing": "copying", "copied": 0, "of": 7})
        self.assertEqual([s["doing"] for s in self.stand.shown], ["copying"] * 2 + ["stopping", "finishing", "starting"])
        self.assertEqual(self.stand.shown[1], {"doing": "copying", "copied": 7, "of": 7})
        self.assertGreater(size, 7)
        self.assertEqual(self.state(), "moved")
        self.assertEqual(self.at(f"{VOLUME}/pgdata/base/2").read_text(), "written while it was copied")
        self.assertEqual(self.at(f"{SYSTEM}.moved-7/pgdata/base/1").read_text(), "rows")
        self.assertEqual(self.at(script.DROPIN).read_text(), UNIT)
        trial = next(what for what in self.stand.log if what.startswith("docker run"))
        self.assertIn(" --network none ", trial)
        self.assertTrue(trial.endswith("sha256:postgres postgres -c archive_mode=on -c archive_command=archive %p -c archive_command= -c listen_addresses="), trial)
        self.assertEqual(self.do("check"), {"state": "moved", "old": f"{SYSTEM}.moved-7"})
        self.assertEqual(self.do()["state"], "moved")  # a second press
        self.assertEqual(self.do(plan=self.plan(back=True, number=8))["state"], "moved")
        self.assertEqual(self.state_running(), SYSTEM)
        self.assertFalse(self.at(script.DROPIN).exists())
        self.assertTrue(self.at(f"{SYSTEM}.moved-7").exists() and self.at(f"{VOLUME}.moved-8").exists())

    def state_running(self):
        self.assertTrue(self.stand.containers["postgres"]["State"]["Running"])
        return self.stand.data_of("postgres").removeprefix(str(self.root))

    def test_cut_off_anywhere_a_restart_ends_it_as_it_was_or_moved(self):
        self.do()
        steps, log = self.stand.done, list(self.stand.log)
        accepted = max(i for i, what in enumerate(log, 1) if what.startswith("write") and what.endswith("journal.json"))
        seen = set()
        for number in range(1, steps + 1):
            for side in ("before", "after"):
                with self.subTest(at=log[number - 1], side=side):
                    self.fresh()
                    self.stand.cut = (number, side)
                    with self.assertRaises(Cut):
                        self.do()
                    self.stand.boot()
                    self.assertIn(self.do("recover")["state"], ("nothing", "back", "moved", "cancelled"))
                    ended = self.state() if self.move.journal() is None or self.move.journal()["phase"] != "copied" else self.dropped()
                    self.assertEqual(ended, "moved" if (number, side) >= (accepted, "after") and (number > accepted or side == "after") else "as it was")
                    seen.add(ended)
                    self.assertEqual(self.do("recover")["state"], "nothing")
                    self.assertEqual(self.do()["state"], "moved")  # and tried again, it moves
                    self.assertEqual(self.state(), "moved")
        self.assertEqual(seen, {"as it was", "moved"})

    # A first copy that is whole waits for the switch: PostgreSQL never stopped for it.
    def dropped(self):
        self.assertEqual(self.state_running(), SYSTEM)
        self.do("cancel")
        return self.state()

    def test_cut_off_while_it_ends_a_cut_off_move_it_still_ends(self):
        self.do()
        starts = {what: number for number, what in enumerate(self.stand.log, 1)}
        for number in (next(n for what, n in starts.items() if "hold.json up " in what), starts[f"rename {self.root}{VOLUME}.moving-7"], starts[f"rename {self.root}{SYSTEM}"]):
            for again in range(1, 40):
                self.fresh()
                self.stand.cut = (number, "after")
                with self.assertRaises(Cut):
                    self.do()
                self.stand.boot()
                self.stand.done, self.stand.cut = 0, (again, "after")
                try:
                    self.do("recover")
                except Cut:
                    self.stand.boot()
                    self.do("recover")
                self.assertEqual(self.state(), "as it was")

    def test_each_command_that_fails_ends_it_as_it_was_or_moved(self):
        self.do()
        steps, log = self.stand.done, list(self.stand.log)
        self.assertGreater(steps, 60)
        for number in range(1, steps + 1):
            if log[number - 1].split()[0] in ("rename", "write", "remove", "mkdir", "delete"):
                continue
            with self.subTest(fails=log[number - 1]):
                self.fresh()
                self.stand.fail = number
                try:
                    result = self.do()
                    self.assertEqual(result["state"], "moved")
                except script.Refused as why:
                    self.assertNotIn("\n", str(why))
                self.stand.fail = None
                self.do("recover")
                if self.move.journal():
                    self.dropped()
                self.leave_units()
                self.start_timers()
                self.assertIn(self.state(), ("as it was", "moved"))

    # What failed to be put back is said in the result (not_started) or by systemd, and never undoes a move.
    def start_timers(self):
        for name in ("web", "worker"):
            self.stand.start(name)
        self.stand.timers.add("op-works-backup.timer")

    def leave_units(self):
        self.stand.enabled.clear()
        self.at(f"/etc/systemd/system/{script.BOOT_UNIT}").unlink(missing_ok=True)

    def test_what_makes_the_copy_unfit_leaves_it_as_it_was(self):
        cases = {
            "a shutdown that isn't clean": (lambda: setattr(self.stand, "dirty", True), "PostgreSQL didn't shut down cleanly"),
            "a copy PostgreSQL can't start on": (lambda: self.stand.breaks.add(script.TRIAL), "PostgreSQL stopped again as it started (FATAL: could not read)"),
            "a copy without a database": (lambda: setattr(self.stand, "trial_databases", ["postgres"]), "the copy has other databases (postgres)"),
        }
        for what, (make, why) in cases.items():
            with self.subTest(what):
                self.fresh()
                make()
                self.assertEqual(self.refused(), f"{why}. PostgreSQL runs from {SYSTEM} again, as before")
                self.assertEqual(self.state(), "as it was")

    def test_a_postgresql_that_starts_nowhere_says_so_and_the_next_boot_tries_again(self):
        self.stand.breaks.add("postgres")
        self.assertIn("Then PostgreSQL stopped again as it started", self.refused())
        self.assertEqual(self.move.journal()["phase"], "switching")
        self.assertIn("isn't finished on the instance", self.refused("check"))
        self.stand.breaks.clear()
        self.stand.boot()
        self.assertEqual(self.do("recover")["state"], "back")
        self.assertEqual(self.state(), "as it was")

    def test_refuses_before_anything_changes(self):
        def compose(text):
            self.at("/home/engineer/docker-compose/postgres.yml").write_text(text)

        def link():
            self.at(f"{SYSTEM}/pgdata/pg_tblspc").mkdir()
            self.at(f"{SYSTEM}/pgdata/pg_tblspc/16400").symlink_to("/elsewhere")

        def there():
            self.at(VOLUME).mkdir(parents=True)
            self.at(f"{VOLUME}/pgdata").mkdir()

        cases = [
            (lambda: setattr(self.stand, "gigabytes", 0.5), "Not enough free disk on data: PostgreSQL's data is 0.0 GB, and a move needs 1.0 GB free there. It has 0.5 GB"),
            (lambda: self.stand.mounted.clear(), "/srv/data isn't mounted from its volume: run the instance's volumes step first"),
            (lambda: self.stand.stop("postgres"), "PostgreSQL isn't running: start it first"),
            (lambda: compose("services: {}\n"), f"PostgreSQL's compose file binds no data directory that can be read, not {SYSTEM}"),
            (lambda: compose(COMPOSE.format("/srv/other/postgresql/17")), f"PostgreSQL's compose file binds /srv/other/postgresql/17, not {SYSTEM}"),
            (link, "PostgreSQL has a tablespace of its own, which a move would leave behind"),
            (there, f"{VOLUME} holds something already: move it aside first"),
            (lambda: self.at(f"{SYSTEM}.moved-7").mkdir(), f"{SYSTEM}.moved-7 is there already"),
        ]
        for make, why in cases:
            for command in ("check", "copy", "move"):
                with self.subTest(why, command=command):
                    self.fresh()
                    make()
                    self.assertEqual(self.refused(command), why)
                    self.assertFalse(any(what.split()[0] in ("rename", "mkdir") or what.startswith("docker stop") for what in self.stand.log))
        for wrong in ({"id": "7"}, {"to": "/srv/data/docker"}, {"to": SYSTEM}, {"to_volume": "other"}, {"to_volume": None}, {"from": "/etc"}, {"from_volume": "data"}, {"to": "/srv/data/postgresql/17/../x"}):
            self.assertRegex(self.refused("check", self.plan(**wrong)), "isn't")

    def test_a_first_copy_that_fails_or_isnt_used_is_dropped(self):
        self.stand.vanish = True  # files that go while it copies are no failure
        self.assertEqual(self.do("copy")["state"], "copied")
        self.assertTrue(self.at(f"{VOLUME}.moving-7").exists())
        self.assertEqual(self.do("cancel")["state"], "cancelled")
        self.assertEqual(self.state(), "as it was")
        self.do("copy")
        self.do("copy", self.plan(number=9))  # another move's first copy takes its place
        self.assertFalse(self.at(f"{VOLUME}.moving-7").exists())
        self.assertTrue(self.at(f"{VOLUME}.moving-9").exists())

    def test_discards_the_copy_one_move_kept_and_nothing_else(self):
        self.at(f"{SYSTEM}.before-volume").mkdir()
        self.do()
        self.assertEqual(self.do("discard", {"id": 7, "from": SYSTEM})["state"], "discarded")
        self.assertFalse(self.at(f"{SYSTEM}.moved-7").exists())
        self.assertTrue(self.at(f"{SYSTEM}.before-volume").exists() and self.at(f"{VOLUME}/pgdata/PG_VERSION").exists())
        self.assertEqual(self.do("discard", {"id": 7, "from": SYSTEM})["state"], "discarded")  # gone already
        self.do(plan=self.plan(back=True, number=8))
        self.stand.containers["other"]["Mounts"] = [{"Source": f"{self.root}{VOLUME}.moved-8/pgdata", "Destination": "/x"}]
        self.assertEqual(self.refused("discard", {"id": 8, "from": VOLUME, "from_volume": "data"}), f"other uses {VOLUME}.moved-8")
        self.stand.mounted.clear()
        self.assertIn("isn't mounted", self.refused("discard", {"id": 8, "from": VOLUME, "from_volume": "data"}))
        self.assertIn("isn't a copy", self.refused("discard", {"id": 8, "from": "/srv/data"}))

    def test_its_places_are_the_catalogs(self):
        data = yaml.safe_load((ROOT / "roles/postgres/meta/console.yml").read_text())["inputs"]["data_volume"]
        self.assertTrue(script.DATA_DIR.match(data["default_path"]))
        self.assertTrue(script.DATA_DIR.match(f"/srv/data/{data['folder']}"))


if __name__ == "__main__":
    unittest.main()
