"""A real PostgreSQL moved to a volume and back (MOUNT-MOVE), as the console's worker does it: the postgres role and
postgres_move.yml with a local connection, on a loop device with a volume's label, with rows written all the while. Run as a
user with sudo, on a machine that is thrown away: it installs, mounts and writes /opt/postgres, /srv, /etc and ~/docker-compose.
CI does (Infra CI, "PostgreSQL moved for real"); the name keeps it out of unittest's discovery.

    python3 ansible/tests/real_postgres_move.py

An archive that refuses to take a file twice stands in for pgBackRest's: a move must neither lose WAL nor send any again."""
import json
import os
import re
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

ANSIBLE = Path(__file__).resolve().parent.parent
VOLUME = "movetest"
SYSTEM, PLACED = "/opt/postgres/data", f"/srv/{VOLUME}/postgresql/17"
STATE = "/var/lib/op-works/postgres-move"
DROPIN = "/etc/systemd/system/docker.service.d/opw-postgres-volume.conf"
UNIT, BOOT = "opw-postgres-move", "opw-postgres-move-recover.service"
COMPOSE = Path.home() / "docker-compose"
PASSWORD = "only-for-this-test"
ARCHIVE = """services:
  postgres:
    command:
      - postgres
      - -c
      - wal_level=replica
      - -c
      - archive_mode=on
      - -c
      - archive_command=test ! -f /archive/%f && cp %p /archive/%f
      - -c
      - archive_timeout=5
    volumes:
      - type: bind
        source: /tmp/opw-archive
        target: /archive
"""
PLAY = """- hosts: postgres
  gather_subset: [min]
  roles: [postgres]
"""
# Says each row's number only once PostgreSQL has said that it is committed.
WRITER = """while :; do psql -qtAX -h postgres -U app -d app -c "INSERT INTO rows DEFAULT VALUES RETURNING n" 2>/dev/null; sleep 0.02; done"""


def sh(*argv, check=True, **kwargs):
    done = subprocess.run([str(a) for a in argv], capture_output=True, text=True, check=False, **kwargs)
    if check and done.returncode != 0:
        raise AssertionError(f"{' '.join(map(str, argv))}: {done.stdout[-3000:]}{done.stderr[-3000:]}")
    return done


def root(*argv, **kwargs):
    return sh("sudo", *argv, **kwargs)


def there(path):
    return root("test", "-e", path, check=False).returncode == 0


class RealMoveTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = Path(tempfile.mkdtemp())
        image = cls.dir / "volume"
        with open(image, "wb") as handle:
            handle.truncate(4 * 1024 ** 3)
        cls.device = root("losetup", "-f", "--show", image).stdout.strip()
        root("mkfs.ext4", "-q", "-L", f"opw-{VOLUME}", cls.device)
        root("mkdir", "-p", f"/srv/{VOLUME}")
        root("mount", cls.device, f"/srv/{VOLUME}")
        root("udevadm", "settle")
        # A backup's timer, and the owner's own copy from a move by hand, which the role must leave alone.
        for name, text in {"op-works-backup.service": "[Service]\nType=oneshot\nExecStart=/bin/true\n", "op-works-backup.timer": "[Timer]\nOnCalendar=monthly\n[Install]\nWantedBy=timers.target\n"}.items():
            root("tee", f"/etc/systemd/system/{name}", input=text)
        root("systemctl", "daemon-reload")
        root("systemctl", "start", "op-works-backup.timer")
        root("mkdir", "-p", f"{SYSTEM}.before-volume/pgdata")
        root("tee", f"{SYSTEM}.before-volume/pgdata/PG_VERSION", input="17\n")
        root("install", "-d", "-o", "999", "-g", "999", "/tmp/opw-archive")
        COMPOSE.mkdir(exist_ok=True)
        (COMPOSE / "postgres.pgbackrest.yml").write_text(ARCHIVE)
        cls.number = 100
        cls.role(cls, "")
        cls.psql(cls, "CREATE TABLE rows (n int GENERATED ALWAYS AS IDENTITY PRIMARY KEY); ALTER TABLE rows OWNER TO app; CREATE TABLE filler AS SELECT g, repeat(md5(g::text), 20) AS t FROM generate_series(1, 200000) g; CREATE DATABASE \"Second one\"")
        sh("docker", "run", "--detach", "--name", "web", "--network", "postgres_postgres_net", "--restart", "always", "--env", f"PGPASSWORD={PASSWORD}", "postgres:17", "sh", "-c", WRITER)
        sh("docker", "network", "create", "elsewhere", check=False)
        sh("docker", "run", "--detach", "--name", "apart", "--network", "elsewhere", "postgres:17", "sleep", "infinity")

    # As the worker runs them, but for the connection.
    def play(self, file, variables, check=True):
        inventory = self.dir / "hosts.json"
        inventory.write_text(json.dumps({"postgres": {"hosts": {"here": {"ansible_connection": "local", "ansible_python_interpreter": "/usr/bin/python3"}}}}))
        env = dict(os.environ, ANSIBLE_CONFIG=str(self.dir / "ansible.cfg"), ANSIBLE_ROLES_PATH=str(ANSIBLE / "roles"), ANSIBLE_CALLBACK_RESULT_FORMAT="json", ANSIBLE_NOCOLOR="1")
        (self.dir / "ansible.cfg").write_text("")
        done = sh("ansible-playbook", "-i", inventory, "--limit", "here", "--extra-vars", json.dumps(variables), file, check=False, cwd=ANSIBLE, env=env)
        if check and done.returncode != 0:
            raise AssertionError(done.stdout[-6000:] + done.stderr[-3000:])
        return done

    def role(self, volume):
        """The postgres role with its data on the volume, or the system disk. Returns how many tasks changed."""
        play = self.dir / "role.yml"
        play.write_text(PLAY)
        placed = {"postgres_data_volume": volume, "postgres_data_volume_path": PLACED} if volume else {"postgres_data_volume_path": SYSTEM}
        done = RealMoveTest.play(self, play, {"postgres_app_user": "app", "postgres_app_databases": ["app"], "postgres_app_password": PASSWORD, **placed})
        return int(re.search(r"changed=(\d+)", done.stdout)[1])

    def step(self, step, to=VOLUME, number=None, check=True):
        there_, back = {"postgres_move_to_volume": VOLUME}, {"postgres_move_from_volume": VOLUME}
        done = self.play("postgres_move.yml", {"postgres_move_step": step, "postgres_move_id": number or self.number, **(there_ if to else back)}, check=check)
        said = [json.loads(json.loads("{" + line.strip().rstrip(",") + "}")["msg"].split(" ", 1)[1]) for line in done.stdout.splitlines() if '"msg": "OP_WORKS_POSTGRES_MOV' in line]
        return said[-1], [one["doing"] for one in said if "doing" in one]

    def psql(self, sql, database="app"):
        for statement in sql.split("; "):
            done = sh("docker", "exec", "--user", "postgres", "postgres", "psql", "-qtAX", "-v", "ON_ERROR_STOP=1", "-d", database, "-c", statement)
        return done.stdout.strip()

    def rows(self):
        """Every row the writer was told is committed is there."""
        said = {int(n) for n in sh("docker", "logs", "web").stdout.split()}
        self.assertGreater(len(said), 0)
        have = {int(n) for n in self.psql("SELECT n FROM rows").split()}
        self.assertEqual(said - have, set(), "rows that were committed are gone")
        return len(said)

    def where(self):
        return next(m["Source"] for m in json.loads(sh("docker", "inspect", "postgres").stdout)[0]["Mounts"] if m["Destination"] == "/var/lib/postgresql/data")

    def up(self, name):
        return sh("docker", "inspect", "--format", "{{.State.Running}} {{.HostConfig.RestartPolicy.Name}}", name).stdout.strip()

    def settled(self, where):
        self.assertEqual(self.where(), where)
        self.assertEqual((self.up("postgres"), self.up("web")), ("true unless-stopped", "true always"))
        self.assertEqual(self.psql("SELECT count(*) FROM filler"), "200000")
        self.assertEqual(self.psql("SELECT 1", "Second one"), "1")
        self.assertEqual(root("systemctl", "is-active", "op-works-backup.timer").stdout.strip(), "active")
        self.assertFalse(there(f"{STATE}/journal.json"))
        self.assertFalse(there(f"/etc/systemd/system/{BOOT}"))
        self.assertEqual(there(DROPIN), where == PLACED)
        self.assertEqual(root("sh", "-c", f"ls -d {SYSTEM}.moving-* {PLACED}.moving-* 2>/dev/null; true").stdout, "")
        self.assertEqual(sh("docker", "ps", "--all", "--quiet", "--filter", "name=opw-postgres-move-trial").stdout, "")
        before = self.rows()
        time.sleep(3)
        self.assertGreater(self.rows(), before, "the app writes again")

    def archived(self):
        """The archive has every segment once, in order, and none was refused as there already."""
        self.psql("SELECT pg_switch_wal()")
        time.sleep(8)
        self.assertEqual(self.psql("SELECT failed_count FROM pg_stat_archiver"), "0", sh("docker", "logs", "--tail", "20", "postgres").stderr)
        names = sorted(n for n in root("ls", "/tmp/opw-archive").stdout.split() if re.fullmatch("[0-9A-F]{24}", n))
        self.assertEqual({n[:8] for n in names}, {"00000001"})
        counted = [int(n[8:16], 16) * 256 + int(n[16:], 16) for n in names]
        self.assertEqual(counted, list(range(counted[0], counted[-1] + 1)), "a WAL segment is missing")

    def next(self):
        type(self).number += 1
        return self.number

    def test_1_to_the_volume_and_back_with_rows_written_all_the_while(self):
        for to, where, was in ((VOLUME, PLACED, SYSTEM), ("", SYSTEM, PLACED)):
            number = self.next()
            ready, _ = self.step("check", to)
            self.assertEqual((ready["state"], ready["stops"], sorted(ready["databases"])), ("ready", ["web"], ["Second one", "app", "postgres", "template1"]))
            before = self.rows()
            copied, doing = self.step("copy", to)
            self.assertEqual((copied["state"], set(doing)), ("copied", {"copying"}))
            self.assertGreater(self.rows(), before, "it wrote during the first copy")
            self.assertEqual(self.where(), was)
            apart = sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "apart").stdout
            moved, doing = self.step("move", to)
            self.assertLessEqual(set(doing), {"copying", "stopping", "finishing", "starting"})
            self.assertEqual((moved["state"], moved["old"], moved["not_started"]), ("moved", f"{was}.moved-{number}", []))
            print(f"moved to {where}: {moved['bytes'] / 1e6:.0f} MB, stopped for {moved['seconds']} s")
            self.settled(where)
            self.assertEqual(sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "apart").stdout, apart)
            self.assertTrue(there(f"{was}.moved-{number}/pgdata/PG_VERSION"))
            self.assertEqual(self.role(to), 0, "the role finds nothing left to change")
            self.assertEqual(self.step("move", to)[0]["state"], "moved")  # a second press
            self.archived()
        self.assertTrue(there(f"{SYSTEM}.before-volume/pgdata/PG_VERSION"))

    def test_2_the_volume_is_in_use_until_its_old_copy_is_discarded(self):
        unmount = ("/bin/sh", ANSIBLE / "roles/volumes/files/opw-volume-unmount.sh", VOLUME, "postgresql")
        refused = root(*unmount, check=False)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("holds a service's data", refused.stderr)
        self.assertEqual(self.step("discard", "", number=self.number)[0]["state"], "discarded")
        self.assertEqual(root(*unmount).returncode, 0)
        root("mount", self.device, f"/srv/{VOLUME}")

    # The script killed once its journal says phase, with `recover` run as systemd does after it, or only by a boot.
    def killed(self, phase, boot):
        number = self.next()
        self.step("copy")
        plan = json.dumps({"id": number, "from": SYSTEM, "to": PLACED, "from_volume": None, "to_volume": VOLUME, "compose": str(COMPOSE), "unit": f"[Unit]\nRequiresMountsFor=/srv/{VOLUME}\n"})
        after = [] if boot else ["--property=ExecStopPost=/usr/local/sbin/opw-postgres-move recover", "--property=TimeoutStopSec=600"]
        root("systemd-run", f"--unit={UNIT}", "--collect", *after, "/usr/local/sbin/opw-postgres-move", "move", plan)
        for _ in range(6000):
            if f'"phase": "{phase}"' in root("cat", f"{STATE}/journal.json", check=False).stdout:
                break
            time.sleep(0.02)
        else:
            self.fail(f"it was never {phase}")
        root("systemctl", "kill", "--signal=KILL", f"{UNIT}.service", check=False)
        for _ in range(300):
            if root("systemctl", "is-active", UNIT, check=False).stdout.strip() in ("inactive", "failed", "unknown"):
                break
            time.sleep(1)
        if boot:
            self.assertTrue(there(f"/etc/systemd/system/multi-user.target.wants/{BOOT}"), "the next boot ends it")
            root("systemctl", "restart", "docker")  # what was stopped stays so, as at a boot
            root("systemctl", "start", BOOT)
        self.settled(SYSTEM)
        self.assertEqual(self.role(""), 0)

    def test_3_killed_as_it_stops_postgresql_it_runs_from_the_old_place(self):
        self.killed("stopping", boot=False)

    def test_4_killed_as_it_switches_it_runs_from_the_old_place(self):
        self.killed("switching", boot=False)

    def test_5_cut_off_by_a_restart_as_it_switches_the_next_boot_runs_it_from_the_old_place(self):
        self.killed("switching", boot=True)
        self.archived()

    def test_6_without_room_nothing_stops(self):
        started = sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "postgres").stdout
        root("fallocate", "-l", "3G", f"/srv/{VOLUME}/filler")
        self.next()
        for step in ("check", "copy", "move"):
            said, _ = self.step(step, check=False)
            self.assertEqual(said["state"], "refused")
            self.assertIn(f"Not enough free disk on {VOLUME}", said["why"])
        root("rm", f"/srv/{VOLUME}/filler")
        self.assertEqual(sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "postgres").stdout, started)
        self.settled(SYSTEM)

    def test_7_after_all_that_it_still_moves(self):
        self.next()
        self.step("copy")
        self.assertEqual(self.step("move")[0]["state"], "moved")
        self.settled(PLACED)
        self.archived()


if __name__ == "__main__":
    unittest.main(verbosity=2)
