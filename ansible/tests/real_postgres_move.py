"""A real PostgreSQL moved to a volume and back (MOUNT-MOVE), as the console's worker does it: the postgres role and
postgres_move.yml with a local connection, on a loop device with a volume's label, with rows written all the while. Run as a
user with sudo, on a machine that is thrown away: it installs, mounts and writes /opt/postgres, /srv, /etc and ~/docker-compose.
CI does (Infra CI, "PostgreSQL moved for real"), a job for each of PARTS, all at once; the name keeps it out of unittest's discovery.

    python3 ansible/tests/real_postgres_move.py                   # every test, one after another
    python3 ansible/tests/real_postgres_move.py "kills and cancels"  # one part's

It is backed up by pgBackRest as the backup_agent role sets it up, from that role's own files, with one difference: the
repository is a folder here, not a bucket. real_postgres_reboot.py runs the rest of this file in a VM, a part at a time."""
import json
import os
import re
import subprocess
import sys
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
PASSWORD_FILE = "/opt/postgres/.pgpass"
REPOSITORY = "/etc/op-works-backup/pgbackrest/repo"  # under the folder that restore_test.yml gives its own containers
# What backup_agent's tasks do with its files, but for the bucket. The stanza is made by the test.
BACKUPS = """- hosts: postgres
  gather_subset: [min]
  vars:
    role: "{{ lookup('env', 'ANSIBLE_ROLES_PATH') }}/backup_agent"
    dockerfile: "{{ (lookup('file', role ~ '/tasks/pgbackrest.yml') | from_yaml | selectattr('name', 'search', 'Dockerfile$') | first).vars.backup_agent_dockerfile_text }}"
    backup_agent_folder: here
    backup_agent_at: "03:00"
    backup_agent_zone: UTC
  tasks:
    - become: true
      file: {path: "{{ item.path }}", state: directory, owner: "{{ item.owner }}", group: "{{ item.owner }}", mode: "0700"}
      loop:
        - {path: /etc/op-works-backup/image, owner: root}
        - {path: /var/lib/op-works-backup, owner: root}
        - {path: /etc/op-works-backup/pgbackrest, owner: "999"}
        - {path: /etc/op-works-backup/pgbackrest/repo, owner: "999"}
    - become: true
      copy: {dest: /etc/op-works-backup/image/Dockerfile, content: "{{ dockerfile }}"}
    - become: true
      command: docker build --quiet --tag op-works/postgres-pgbackrest:17 /etc/op-works-backup/image
    - become: true
      copy:
        dest: /etc/op-works-backup/pgbackrest/pgbackrest.conf
        owner: "999"
        content: "{{ lookup('template', role ~ '/templates/pgbackrest.conf.j2') | regex_replace('repo1-type=gcs', 'repo1-type=posix') | regex_replace('(?m)^repo1-gcs-.*\\n', '') | regex_replace('(?m)^repo1-path=.*$', 'repo1-path=/etc/pgbackrest/repo') }}"
    - copy:
        dest: "{{ ansible_facts['user_dir'] }}/docker-compose/postgres.pgbackrest.yml"
        content: |
          {{ lookup('file', role ~ '/templates/postgres.pgbackrest.yml.j2') }}
                - type: bind
                  source: /etc/op-works-backup/pgbackrest/repo
                  target: /etc/pgbackrest/repo
    - become: true
      template: {src: "{{ role }}/templates/{{ item.src }}", dest: "{{ item.dest }}", mode: "{{ item.mode }}"}
      loop:
        - {src: op-works-backup-pgbackrest.sh.j2, dest: /usr/local/sbin/op-works-backup, mode: "0700"}
        - {src: op-works-backup-pgbackrest.service.j2, dest: /etc/systemd/system/op-works-backup-full.service, mode: "0644", type: full}
        - {src: op-works-backup-pgbackrest.service.j2, dest: /etc/systemd/system/op-works-backup-diff.service, mode: "0644", type: diff}
        - {src: op-works-backup-pgbackrest.timer.j2, dest: /etc/systemd/system/op-works-backup-full.timer, mode: "0644", type: full}
        - {src: op-works-backup-pgbackrest.timer.j2, dest: /etc/systemd/system/op-works-backup-diff.timer, mode: "0644", type: diff}
"""
AGENT = {"backup_agent_method": "pgbackrest", "backup_agent_databases": ["app"]}
OPENED = {"postgres_used_by": "other_instances"}
PLAY = """- hosts: postgres
  gather_subset: [min]
  roles: [postgres]
"""
# A function of the app's that would be the superuser if whoever runs it could.
CLIMBS = """CREATE FUNCTION climbs() RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    RESET ROLE;
    ALTER ROLE app SUPERUSER;
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
  RETURN true;
END $$"""
# What each of CI's jobs runs, on a machine of its own, after the same setup: PostgreSQL on the system disk, and nothing of it on
# the volume. In a part, each test starts from where the one before it ended, in the class's order. test_7 is in every part: that
# it still moves after what that part did, and that the first backup and the WAL since give every row again.
PARTS = {
    "moves and restores": [
        "test_1_to_the_volume_and_back_with_rows_written_all_the_while",
        "test_1b_a_restore_from_each_kind_of_backup_beside_the_database_and_in_its_place",
        "test_1c_a_restore_to_a_time_takes_the_backup_from_before_it_or_none",
        "test_2_the_volume_is_in_use_until_its_old_copy_is_discarded",
        "test_7_after_all_that_it_still_moves",
    ],
    "kills and cancels": [
        "test_3_killed_as_it_stops_postgresql_it_runs_from_the_old_place",
        "test_4_killed_as_it_switches_it_runs_from_the_old_place",
        "test_5_cut_off_by_a_restart_as_it_switches_the_next_boot_runs_it_from_the_old_place",
        "test_5b_whether_a_stopped_app_shows_as_running",
        "test_5c_a_new_move_waits_for_the_last_ones_recovery",
        "test_6_without_room_nothing_stops",
        "test_6b_a_cancel_with_the_data_on_the_old_disk_touches_nothing",
        "test_6c_a_cancel_stops_nothing_and_drops_the_first_copy_that_was_left",
        "test_7_after_all_that_it_still_moves",
    ],
    # All of it with PostgreSQL open to other instances, from its first test to its last.
    "size and waiting": [
        "test_2b_opened_to_other_instances_only_the_apps_user_signs_in",
        "test_7_after_all_that_it_still_moves",
        "test_7b_a_cancel_with_the_data_on_the_new_disk_says_so_and_touches_nothing",
        "test_8_the_stop_goes_with_what_changed_and_not_with_how_much_there_is",
        "test_9_a_container_that_removes_itself_is_waited_for_and_never_stopped",
        "test_9b_taken_back_it_is_as_it_was",
    ],
}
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
    opened = {}  # the postgres role's setting, once other instances may use it

    @classmethod
    def setUpClass(cls):
        cls.dir = Path(tempfile.mkdtemp())
        cls.number = 100
        image = cls.dir / "volume"
        with open(image, "wb") as handle:
            handle.truncate(10 * 1024 ** 3)
        cls.device = root("losetup", "-f", "--show", image).stdout.strip()
        cls.prepare()

    @classmethod
    def prepare(cls):
        """PostgreSQL on the system disk, a volume beside it, an app that writes, and pgBackRest's first backup."""
        root("mkfs.ext4", "-q", "-L", f"opw-{VOLUME}", cls.device)
        root("mkdir", "-p", f"/srv/{VOLUME}")
        root("tee", "--append", "/etc/fstab", input=f"LABEL=opw-{VOLUME} /srv/{VOLUME} ext4 defaults,nofail 0 2\n")  # opw-volume's own line
        root("systemctl", "daemon-reload")
        root("udevadm", "settle")
        root("mount", f"/srv/{VOLUME}")
        COMPOSE.mkdir(exist_ok=True)
        cls.new_on_the_volume(cls)
        # The owner's own copy from a move by hand, which the role must leave alone.
        root("mkdir", "-p", f"{SYSTEM}.before-volume/pgdata")
        root("tee", f"{SYSTEM}.before-volume/pgdata/PG_VERSION", input="17\n")
        (cls.dir / "backups.yml").write_text(BACKUPS)
        cls.play(cls, cls.dir / "backups.yml", {})
        cls.role(cls, "")
        root("systemctl", "enable", "--now", "op-works-backup-full.timer", "op-works-backup-diff.timer")
        cls.pgbackrest("stanza-create")
        cls.pgbackrest("check")
        cls.psql(cls, "SELECT pg_stat_reset_shared('archiver')")  # what it failed to send before there was a stanza
        cls.psql(cls, "CREATE TABLE rows (n int GENERATED ALWAYS AS IDENTITY PRIMARY KEY); ALTER TABLE rows OWNER TO app; CREATE TABLE filler AS SELECT g, repeat(md5(g::text), 20) AS t FROM generate_series(1, 200000) g; CREATE DATABASE \"Second one\"")
        sh("docker", "run", "--detach", "--name", "web", "--network", "postgres_postgres_net", "--restart", "always", "--env", f"PGPASSWORD={PASSWORD}", "postgres:17", "sh", "-c", WRITER)
        cls.play(cls, "backup_now.yml", AGENT)
        sh("docker", "run", "--detach", "--name", "apart", "--network", "elsewhere", "postgres:17", "sleep", "infinity")

    def new_on_the_volume(self):
        """A new instance's PostgreSQL with its data on a volume from the start, then gone without a trace. Before
        anything else makes /opt/postgres, which hid that the role didn't."""
        if there("/opt/postgres"):
            raise AssertionError("/opt/postgres is there already, so this would try nothing")
        # Opened to other instances from its very start, the one way that no other test here goes.
        sh("docker", "network", "create", "elsewhere", check=False)
        self.opened = OPENED
        self.role(self, VOLUME, "-vvv")  # which prints everything that each task returned
        RealMoveTest.password(self)
        if RealMoveTest.psql(self, "SELECT 1", "app").strip() != "1" or not there(f"{PLACED}/pgdata/PG_VERSION") or there(SYSTEM):
            raise AssertionError("PostgreSQL's data isn't on the volume, and only there")
        if (again := self.role(self, VOLUME)):
            raise AssertionError(f"a second run changed something: {again}")
        if self.read(PASSWORD_FILE) != self.made:
            raise AssertionError("a second run made another password")
        RealMoveTest.only_the_app(self)
        self.opened = {}
        sh("docker", "compose", "--project-name", "postgres", "--file", COMPOSE / "postgres.yml", "down")
        root("rm", "-r", "/opt/postgres", f"/srv/{VOLUME}/postgresql", COMPOSE / "postgres.yml", DROPIN)
        root("systemctl", "daemon-reload")

    @staticmethod
    def read(path):
        return root("cat", path).stdout

    def password(self):
        """The superuser's password, as the role made it: its own user's alone, whole, and in nothing Ansible printed."""
        self.made = self.read(PASSWORD_FILE)
        folder = root("ls", "-A", Path(PASSWORD_FILE).parent).stdout.split()
        found = (root("stat", "--format", "%u:%g %a", PASSWORD_FILE).stdout.strip(), bool(re.fullmatch(r"[A-Za-z0-9+/]{43}=", self.made)), self.made in self.said, [name for name in folder if name.startswith(".")])
        if found != ("999:999 600", True, False, [Path(PASSWORD_FILE).name]):
            raise AssertionError(f"the password file isn't as it should be: {found}")
        # A check says that it is missing, and makes none. With it there, it has nothing to say.
        if (changes := self.role(self, VOLUME, "--check")):
            raise AssertionError(f"a check would change something: {changes}")
        root("mv", PASSWORD_FILE, "/opt/kept-password")
        changes = [name for name, _ in self.role(self, VOLUME, "--check")]
        if changes != ["postgres : Make the password file"] or there(PASSWORD_FILE):
            raise AssertionError(f"a check without it would change {changes}, and made it: {there(PASSWORD_FILE)}")
        root("mv", "/opt/kept-password", PASSWORD_FILE)

    # As the worker runs them, but for the connection.
    def play(self, file, variables, check=True, flags=(), **more):
        inventory = self.dir / "hosts.json"
        inventory.write_text(json.dumps({group: {"hosts": {"here": {"ansible_connection": "local", "ansible_python_interpreter": "/usr/bin/python3"}}} for group in ("postgres", "backup_agent")}))
        env = dict(os.environ, ANSIBLE_CONFIG=str(self.dir / "ansible.cfg"), ANSIBLE_ROLES_PATH=str(ANSIBLE / "roles"), ANSIBLE_FILTER_PLUGINS=str(ANSIBLE / "filter_plugins"), ANSIBLE_CALLBACK_RESULT_FORMAT="json", ANSIBLE_NOCOLOR="1", OP_WORKS_PGBACKREST_PASSPHRASE="only-for-this-test-" * 2, **more)
        (self.dir / "ansible.cfg").write_text("")
        try:
            done = sh("ansible-playbook", "-i", inventory, "--limit", "here", "--extra-vars", json.dumps(variables), *flags, file, check=False, cwd=ANSIBLE, env=env, timeout=780)
        except subprocess.TimeoutExpired as late:
            stands = root("sh", "-c", f"cat {STATE}/journal.json {STATE}/progress.json | cut -c1-600; docker ps --all; ps -eo pid,etime,args | grep -v ']$' | tail -60; "
                                      f"journalctl --no-pager --lines 40 --unit {UNIT} --unit {BOOT}; docker logs --tail 20 postgres 2>&1", check=False).stdout
            raise AssertionError(f"{file} {variables} didn't end: {(late.stdout or b'')[-3000:].decode()}\n{stands}") from None
        if check and done.returncode != 0:
            raise AssertionError(done.stdout[-6000:] + done.stderr[-3000:])
        return done

    def role(self, volume, *flags):
        """The postgres role with its data on the volume, or the system disk. Returns the tasks that changed something."""
        play = self.dir / "role.yml"
        play.write_text(PLAY)
        placed = {"postgres_data_volume": volume, "postgres_data_volume_path": PLACED} if volume else {"postgres_data_volume_path": SYSTEM}
        done = RealMoveTest.play(self, play, {"postgres_app_user": "app", "postgres_app_databases": ["app"], "postgres_app_password": PASSWORD, **placed, **self.opened}, flags=flags)
        self.said = done.stdout
        return re.findall(r"^TASK \[(.+?)\] \**\n(?:(?!TASK|PLAY).*\n)*?changed: ((?:(?!TASK|PLAY).*\n)*)", done.stdout, re.M)

    def step(self, step, to=VOLUME, number=None, check=True, **more):
        there_, back = {"postgres_move_to_volume": VOLUME}, {"postgres_move_from_volume": VOLUME}
        done = self.play("postgres_move.yml", {"postgres_move_step": step, "postgres_move_id": number or self.number, **more, **(there_ if to else back)}, check=check)
        said = [json.loads(json.loads("{" + line.strip().rstrip(",") + "}")["msg"].split(" ", 1)[1]) for line in done.stdout.splitlines() if '"msg": "OP_WORKS_POSTGRES_MOV' in line]
        return said[-1], [one["doing"] for one in said if "doing" in one]

    def psql(self, sql, database="app", user="postgres"):
        for statement in sql.split("; "):
            done = sh("docker", "exec", "--user", "postgres", "postgres", "psql", "-qtAX", "-v", "ON_ERROR_STOP=1", "-U", user, "-d", database, "-c", statement)
        return done.stdout.strip()

    @staticmethod
    def pgbackrest(*what):
        return sh("docker", "exec", "--user", "postgres", "postgres", "pgbackrest", "--stanza=main", *what).stdout

    @staticmethod
    def told():
        """The rows that the writer was told are committed."""
        return {int(n) for n in sh("docker", "logs", "web").stdout.split() if n.isdigit()}

    def rows(self):
        """Every row the writer was told is committed is there."""
        said = self.told()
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
        self.assertEqual(sh("docker", "port", "postgres").stdout.strip(), "5432/tcp -> 0.0.0.0:5432" if self.opened else "")
        self.assertEqual(self.psql("SELECT count(*) FROM filler"), "200000")
        self.assertEqual(self.psql("SELECT 1", "Second one"), "1")
        self.assertEqual(root("systemctl", "is-active", "op-works-backup-full.timer", "op-works-backup-diff.timer").stdout.split(), ["active"] * 2)
        self.assertFalse(there(f"{STATE}/journal.json"))
        self.assertFalse(there(f"/etc/systemd/system/{BOOT}"))
        self.assertEqual(there(DROPIN), where == PLACED)
        self.assertEqual(root("sh", "-c", f"ls -d {SYSTEM}.moving-* {PLACED}.moving-* 2>/dev/null; true").stdout, "")
        self.assertEqual(sh("docker", "ps", "--all", "--quiet", "--filter", "name=opw-postgres-move-trial").stdout, "")
        before = self.rows()
        time.sleep(3)
        self.assertGreater(self.rows(), before, "the app writes again")

    def archived(self):
        """pgBackRest gets WAL, and has every segment once: it keeps one that comes again with other content as a second file."""
        self.pgbackrest("check")  # switches WAL and waits until the repository has it
        self.assertEqual(self.psql("SELECT failed_count FROM pg_stat_archiver"), "0", sh("docker", "logs", "--tail", "20", "postgres").stderr)
        files = root("find", f"{REPOSITORY}/archive", "-type", "f", "-printf", "%f\\n").stdout.split()
        names = sorted(m[1] for m in (re.match(r"([0-9A-F]{24})-[0-9a-f]{40}", n) for n in files) if m)
        self.assertEqual({n[:8] for n in names}, {"00000001"})
        counted = [int(n[8:16], 16) * 256 + int(n[16:], 16) for n in names]
        self.assertEqual(counted, list(range(counted[0], counted[-1] + 1)), "a WAL segment is missing, or is there twice")

    def replayed(self):
        """The backup from before any move, and the WAL since, give every row again: archiving has no gap across a move."""
        told = self.told()
        self.pgbackrest("check")
        first = json.loads(self.pgbackrest("info", "--output=json"))[0]["backup"][0]["label"]
        place = "/var/lib/op-works-backup/replayed"
        root("install", "-d", "-o", "999", "-g", "999", "-m", "0700", place, f"{place}/pgdata")
        with_it = ("--volume", "/etc/op-works-backup/pgbackrest:/etc/pgbackrest:ro", "--volume", f"{place}:/var/lib/postgresql/data")
        sh("docker", "run", "--rm", "--user", "postgres", *with_it, "op-works/postgres-pgbackrest:17", "pgbackrest", "--stanza=main", f"--set={first}", "--archive-mode=off", "restore")
        sh("docker", "run", "--detach", "--name", "replayed", "--env", "PGDATA=/var/lib/postgresql/data/pgdata", *with_it, "op-works/postgres-pgbackrest:17", "postgres", "-c", "archive_mode=off", "-c", "hot_standby=off")
        ask = ("docker", "exec", "--user", "postgres", "replayed", "psql", "-qtAX", "-d", "app", "-c")
        for _ in range(150):
            if sh(*ask, "SELECT pg_is_in_recovery()", check=False).stdout.strip() == "f":
                break
            time.sleep(2)
        have = {int(n) for n in sh(*ask, "SELECT n FROM rows").stdout.split()}
        self.assertEqual(told - have, set(), "rows that were committed can't be restored")
        sh("docker", "rm", "--force", "--volumes", "replayed")
        root("rm", "-rf", place)

    def backed_up(self):
        """Back up now, and the console's restore test of that backup, as its runs do them."""
        told = len(self.told())
        done = self.play("backup_now.yml", AGENT).stdout
        self.assertIn('\\"result\\": \\"success\\"', done)
        done = self.play("restore_test.yml", {**AGENT, "backup_agent_restore_tables": ["rows", "filler"]}).stdout
        said = json.loads(json.loads("{" + next(line for line in done.splitlines() if '"msg": "OP_WORKS_RESTORE_TEST' in line).strip().rstrip(",") + "}")["msg"].split(" ", 1)[1])
        tables, counts = said["app"]
        self.assertEqual((tables, counts["filler"]), (2, 200000))
        self.assertGreaterEqual(counts["rows"], told)

    def next(self):
        type(self).number += 1
        return self.number

    def test_1_to_the_volume_and_back_with_rows_written_all_the_while(self):
        for to, where, was in ((VOLUME, PLACED, SYSTEM), ("", SYSTEM, PLACED)):
            number = self.next()
            ready, _ = self.step("check", to)
            self.assertEqual(ready["waits_for"], [])
            self.assertEqual((ready["state"], ready["stops"], sorted(ready["databases"])), ("ready", ["web"], ["Second one", "app", "postgres", "template1"]))
            before = self.rows()
            copied, doing = self.step("copy", to)
            self.assertEqual(copied["state"], "copied")
            self.assertLessEqual(set(doing), {"copying", "comparing"})
            self.assertGreater(self.rows(), before, "it wrote during the first copy")
            self.assertEqual(self.where(), was)
            apart = sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "apart").stdout
            moved, doing = self.step("move", to)
            self.assertLessEqual(set(doing), {"comparing", "waiting", "stopping", "finishing", "starting"})
            self.assertEqual((moved["state"], moved["old"], moved["not_started"]), ("moved", f"{was}.moved-{number}", []))
            print(f"moved to {where}: {moved['bytes'] / 1e6:.0f} MB, stopped for {moved['seconds']} s")
            self.settled(where)
            self.assertEqual(sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "apart").stdout, apart)
            self.assertTrue(there(f"{was}.moved-{number}/pgdata/PG_VERSION"))
            self.assertEqual(self.role(to), [], "the role finds nothing left to change")
            self.assertEqual(self.step("move", to)[0]["state"], "moved")  # a second press
            self.archived()
            self.backed_up()
        self.replayed()
        self.assertTrue(there(f"{SYSTEM}.before-volume/pgdata/PG_VERSION"))

    def restore(self, method, mode, to=None, database="spare", check=True):
        """The console's restore run: of the newest backup, or to a moment."""
        done = self.play("restore.yml", {**AGENT, "backup_agent_method": method, "postgres_app_user": "app"}, check=False, ANSIBLE_VERBOSITY="1", OP_WORKS_RESTORE_DUMPS=str(self.dir / "dumps"), OP_WORKS_RESTORE_DATABASE=database,
                         OP_WORKS_RESTORE_INTO=f"{database}_restored", OP_WORKS_RESTORE_TIME=time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(to)) if to else "",
                         OP_WORKS_RESTORE_MODE=mode, OP_WORKS_RESTORE_KEEP=f"{database}_before", OP_WORKS_RESTORE_DEADLINE=str(int(time.time()) + 30000))
        if check:
            self.assertEqual(done.returncode, 0, done.stdout[-9000:] + done.stderr[-3000:])
        return done

    def holds(self, database):
        """Its rows, what is said of its table, whose it is, and its extensions with their schemas."""
        return (self.psql("SELECT string_agg(n::text, ',' ORDER BY n) FROM kept", database),
                self.psql("SELECT obj_description('kept'::regclass) || ', ' || pg_get_userbyid(relowner) FROM pg_class WHERE oid = 'kept'::regclass", database),
                self.psql("SELECT string_agg(extname || ' in ' || extnamespace::regnamespace, ', ' ORDER BY extname) FROM pg_extension WHERE extname <> 'plpgsql'", database))

    def gained_nothing(self, database):
        """The app's user is no superuser for its function's trying, and owns the extensions it may make, so it can change them."""
        self.assertEqual(self.psql("SELECT rolsuper FROM pg_roles WHERE rolname = 'app'"), "f")
        self.assertEqual(self.psql("SELECT string_agg(extname || ' ' || pg_get_userbyid(extowner), ', ' ORDER BY extname) FROM pg_extension WHERE extname <> 'plpgsql'", database),
                         "citext app, cube app, earthdistance postgres, pg_trgm app, pgcrypto app, uuid-ossp app")
        self.psql("ALTER EXTENSION pg_trgm UPDATE; COMMENT ON EXTENSION pg_trgm IS 'text similarity measurement and index searching based on trigrams'", database, "app")
        self.assertIn("gin (words gin_trgm_ops)", self.psql("SELECT indexdef FROM pg_indexes WHERE indexname = 'kept_words'", database))

    def test_1b_a_restore_from_each_kind_of_backup_beside_the_database_and_in_its_place(self):
        """On a database of its own, as the app's must keep every row for the tests after this. pg_dump's backups go to a bucket, which
        isn't here: the dump the worker would fetch is made by hand, and the unit that Replace starts does nothing."""
        self.dumps = self.dir / "dumps"
        self.dumps.mkdir()
        root("tee", "/etc/systemd/system/op-works-backup.service", input="[Service]\nType=oneshot\nExecStart=/bin/true\n")
        root("systemctl", "daemon-reload")
        for method in ("pgbackrest", "pg_dump"):
            with self.subTest(method):
                self.psql("CREATE DATABASE spare OWNER app; ALTER DATABASE spare SET work_mem = '5MB'")
                self.psql("CREATE EXTENSION pgcrypto; CREATE EXTENSION \"uuid-ossp\"; CREATE EXTENSION cube; CREATE EXTENSION earthdistance; CREATE SCHEMA \"Apart from it\" AUTHORIZATION app; CREATE EXTENSION citext SCHEMA \"Apart from it\"", "spare")
                # The app's own, as an app makes them. Its function tries to be the superuser each time a row is written.
                self.psql(CLIMBS, "spare", "app")
                self.psql("CREATE EXTENSION pg_trgm; CREATE TABLE kept (n int CHECK (climbs()), id uuid DEFAULT uuid_generate_v4(), mail \"Apart from it\".citext, words text); CREATE INDEX kept_words ON kept USING gin (words gin_trgm_ops); "
                          "COMMENT ON TABLE kept IS 'what is kept'; INSERT INTO kept VALUES (1)", "spare", "app")
                if method == "pg_dump":
                    with open(self.dumps / "spare.dump", "wb") as dump:
                        subprocess.run(["docker", "exec", "--user", "postgres", "postgres", "pg_dump", "--format=custom", "spare"], stdout=dump, check=True)
                else:
                    self.play("backup_now.yml", AGENT)
                self.psql("INSERT INTO kept VALUES (2)", "spare", "app")
                rest = ("what is kept, app", 'citext in "Apart from it", cube in public, earthdistance in public, pg_trgm in public, pgcrypto in public, uuid-ossp in public')
                self.assertEqual(self.holds("spare"), ("1,2", *rest))

                self.restore(method, "new")
                self.assertEqual((self.holds("spare_restored"), self.holds("spare")), (("1", *rest), ("1,2", *rest)))
                self.gained_nothing("spare_restored")
                self.psql("DROP DATABASE spare_restored")

                self.restore(method, "replace")
                self.assertEqual((self.holds("spare"), self.holds("spare_before")), (("1", *rest), ("1,2", *rest)))
                self.assertEqual(self.psql("SELECT string_agg(datname || ' ' || datconnlimit || ' ' || pg_get_userbyid(datdba), ', ' ORDER BY datname) FROM pg_database WHERE datname LIKE 'spare%'"), "spare -1 app, spare_before 0 app")
                self.gained_nothing("spare")
                self.assertEqual(self.psql("SHOW work_mem", "spare"), "5MB")
                self.assertFalse(there("/var/lib/op-works-backup/restore"))
                self.assertNotEqual(sh("docker", "exec", "postgres", "test", "-e", "/tmp/op-works-restore", check=False).returncode, 0)
                self.psql("DROP DATABASE spare; DROP DATABASE spare_before")
        # The weekly test of a dump, which loads it in the same way into a server of its own.
        done = self.play("restore_test.yml", {**AGENT, "backup_agent_method": "pg_dump", "backup_agent_databases": ["spare"], "backup_agent_restore_tables": ["kept"], "postgres_app_user": "app"}, OP_WORKS_RESTORE_DUMPS=str(self.dumps)).stdout
        self.assertIn('OP_WORKS_RESTORE_TEST {\\"spare\\": [1, {\\"kept\\": 1}]}', done)
        root("rm", "/etc/systemd/system/op-works-backup.service")
        root("systemctl", "daemon-reload")
        self.rows()

    def test_1c_a_restore_to_a_time_takes_the_backup_from_before_it_or_none(self):
        listed = lambda: json.loads(self.pgbackrest("info", "--output=json"))[0]["backup"]
        newest = lambda database="app": int(self.psql("SELECT max(n) FROM rows", database))
        databases = lambda: self.psql("SELECT string_agg(datname || ' ' || datconnlimit, ', ' ORDER BY datname) FROM pg_database")
        # Replaced at the end: the app's own must keep every row, for the tests after this.
        self.psql("CREATE DATABASE spare OWNER app")
        self.psql("CREATE EXTENSION pgcrypto; CREATE TABLE kept (n int); INSERT INTO kept VALUES (1)", "spare")
        before, was = newest(), databases()
        time.sleep(2)
        between = int(time.time())
        time.sleep(2)
        after = newest()
        self.psql("INSERT INTO kept VALUES (2)", "spare")
        self.play("backup_now.yml", AGENT)
        backups = listed()
        self.assertGreater(backups[-1]["timestamp"]["start"], between)

        oldest = backups[0]["timestamp"]
        during = (oldest["start"] + oldest["stop"]) // 2
        self.assertLess(during, oldest["stop"])
        for when, mode in ((oldest["start"] - 60, "new"), (during, "new"), (during, "replace")):
            with self.subTest(f"{when - oldest['start']} s after the oldest began, {mode}"):
                done = self.restore("pgbackrest", mode, when, "app", check=False)
                self.assertNotEqual(done.returncode, 0)
                self.assertIn('"msg": "OP_WORKS_RESTORE_NO_BACKUP"', done.stdout)
                self.assertEqual(databases(), was)

        done = self.restore("pgbackrest", "new", between, "app")
        chosen = [one["label"] for one in backups if one["timestamp"]["stop"] < between][-1]
        self.assertNotEqual(chosen, backups[-1]["label"])
        self.assertIn(f"--set={chosen}", done.stdout)
        self.assertGreaterEqual(newest("app_restored"), before)
        self.assertLessEqual(newest("app_restored"), after)
        self.psql("DROP DATABASE app_restored", "postgres")

        done = self.restore("pgbackrest", "replace", between)
        self.assertIn(f"--set={chosen}", done.stdout)
        self.assertEqual([self.psql("SELECT string_agg(n::text, ',' ORDER BY n) FROM kept", one) for one in ("spare", "spare_before")], ["1", "1,2"])
        self.assertEqual(listed()[-1]["type"], "full", "it was backed up before it was replaced")
        self.psql("DROP DATABASE spare; DROP DATABASE spare_before", "postgres")
        self.assertGreater(newest(), after, "the app wrote all the while")

    def test_2_the_volume_is_in_use_until_its_old_copy_is_discarded(self):
        unmount = ("/bin/sh", ANSIBLE / "roles/volumes/files/opw-volume-unmount.sh", VOLUME, "postgresql")
        refused = root(*unmount, check=False)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("holds a service's data", refused.stderr)
        self.assertEqual(self.step("discard", "", number=self.number)[0]["state"], "discarded")
        self.assertEqual(root(*unmount).returncode, 0)
        root("mount", self.device, f"/srv/{VOLUME}")

    def from_outside(self, user="app", password=PASSWORD, database="app"):
        """What PostgreSQL answers one that isn't on its Docker network, at the address of this machine."""
        address = sh("hostname", "-I").stdout.split()[0]
        done = sh("docker", "run", "--rm", "--network", "elsewhere", "--env", f"PGPASSWORD={password}", "--env", "PGCONNECT_TIMEOUT=10", "postgres:17",
                  "psql", "-qtAX", "-h", address, "-U", user, "-d", database, "-c", "SELECT current_user", check=False)
        return done.stdout.strip() or done.stderr.strip()

    def only_the_app(self):
        """The app's user signs in from outside with its password, and neither another password nor the superuser does."""
        ask, own = lambda *who: RealMoveTest.from_outside(self, *who), RealMoveTest.read(PASSWORD_FILE)
        said = [ask(), ask("app", "another"), ask("postgres", own, "postgres"), ask("postgres", own)]
        if said[0] != "app" or "password authentication failed" not in said[1] or any("pg_hba.conf rejects connection" not in one for one in said[2:]):
            raise AssertionError(f"from outside: {said}")

    def files(self):
        return self.read(COMPOSE / "postgres.yml"), self.read(f"{self.where()}/pgdata/pg_hba.conf")

    def test_2b_opened_to_other_instances_only_the_apps_user_signs_in(self):
        cls = type(self)
        cls.closed = self.files()
        self.assertEqual(self.role(""), [])
        self.assertIn("refused", self.from_outside().lower())
        cls.opened = OPENED
        sh("docker", "run", "--detach", "--name", "taken", "--publish", "127.0.0.1:5432:5432", "postgres:17", "sleep", "infinity")
        self.assertRaisesRegex(AssertionError, "listens on port 5432 already", self.role, "")
        sh("docker", "rm", "--force", "taken")
        names = [name for name, _ in self.role("", "--check")]
        self.assertIn("postgres : Create compose file", names)
        self.assertIn("postgres : Let only the app's user in from other instances", names)
        self.assertEqual(self.files(), self.closed, "nothing was written so far")
        # A line that PostgreSQL can't read: it would be down once its container was made again.
        hba = f"{SYSTEM}/pgdata/pg_hba.conf"
        root("sh", "-c", f"echo 'host all app 10.0.0.0/8 scram-sha-256 foo=1' >> {hba}")
        broken = self.files()
        self.assertRaisesRegex(AssertionError, r"can't read its pg_hba.conf \(line \d+: [^)]*foo", self.role, "")
        self.assertEqual(self.files(), broken, "as it was")
        self.assertEqual(root("ls", "-A", f"{SYSTEM}/pgdata").stdout.count("op-works"), 0)
        self.assertEqual((sh("docker", "port", "postgres").stdout, self.psql("SELECT 1")), ("", "1"))
        root("sed", "-i", "/foo=1/d", hba)
        self.assertEqual(self.files(), self.closed)
        self.role("")
        self.settled(SYSTEM)
        self.only_the_app()
        self.assertEqual(self.role(""), [], "the role finds nothing left to change")
        self.archived()
        self.backed_up()

    def test_9b_taken_back_it_is_as_it_was(self):
        self.assertEqual(self.from_outside(), "app", "after the moves too")
        type(self).opened = {}
        where = self.where()
        on = VOLUME if where == PLACED else ""
        self.role(on)
        self.settled(where)
        self.assertIn("refused", self.from_outside().lower())
        self.assertEqual(self.files(), (self.closed[0].replace(f"source: {SYSTEM}\n", f"source: {where}\n"), self.closed[1]))
        self.assertEqual(self.role(on), [])

    def start(self, number, recovers=True, runs="/usr/local/sbin/opw-postgres-move", ready=lambda: None):
        """The first copy, then the move in its unit, as postgres_move.yml starts it. ready is called in between."""
        self.step("copy", number=number)
        ready()
        unit = (ANSIBLE / "roles/postgres/templates/opw-postgres-volume.conf.j2").read_text()
        plan = json.dumps({"id": number, "from": SYSTEM, "to": PLACED, "from_volume": None, "to_volume": VOLUME, "compose": str(COMPOSE), "unit": unit.replace("{{ postgres_data_volume }}", VOLUME)})
        after = ["--property=ExecStopPost=/usr/local/sbin/opw-postgres-move recover", "--property=TimeoutStopSec=1800"] if recovers else []
        root("systemd-run", f"--unit={UNIT}", "--collect", *after, runs, "move", plan)

    # The script killed once its journal says phase, with `recover` run as systemd does after it, or only by a boot.
    def killed(self, phase, boot):
        self.start(self.next(), recovers=not boot)
        # The phase lasts for as long as PostgreSQL takes to start from the new place: seconds, and this looks many times in each.
        while root("systemctl", "is-active", UNIT, check=False).stdout.strip() in ("active", "activating"):
            if f'"phase": "{phase}"' in root("cat", f"{STATE}/journal.json", check=False).stdout:
                break
            time.sleep(0.02)
        else:
            self.fail(f"it was never {phase}: {root('journalctl', '--no-pager', '--lines', '30', '--unit', UNIT, '--unit', BOOT).stdout}")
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
        self.assertEqual(self.role(""), [])

    def test_3_killed_as_it_stops_postgresql_it_runs_from_the_old_place(self):
        self.killed("stopping", boot=False)

    def test_4_killed_as_it_switches_it_runs_from_the_old_place(self):
        for _ in range(5):
            self.killed("switching", boot=False)

    def test_5_cut_off_by_a_restart_as_it_switches_the_next_boot_runs_it_from_the_old_place(self):
        self.killed("switching", boot=True)
        self.archived()

    def test_5b_whether_a_stopped_app_shows_as_running(self):
        """`docker ps` lists a container now and then after its stop has returned (once in 150 on 2026-12-24), though it isn't
        running: the move once took its own app for a new one by it. So the script asks for each container's own state."""
        sh("docker", "run", "--detach", "--name", "brief", "--network", "postgres_postgres_net", "--restart", "always", "--env", f"PGPASSWORD={PASSWORD}", "postgres:17", "sh", "-c", WRITER.replace("INSERT INTO rows DEFAULT VALUES RETURNING n", "SELECT 1"))
        listed = running = 0
        for _ in range(150):
            sh("docker", "start", "brief")
            time.sleep(0.2)
            sh("docker", "stop", "--time", "30", "brief")
            seen = sh("docker", "ps", "--quiet", "--no-trunc", "--filter", "name=brief").stdout.split()
            now = json.loads(sh("docker", "inspect", "brief").stdout)[0]
            listed += now["Id"] in seen
            running += now["State"]["Running"]
            self.assertFalse(now["State"]["Running"])
        time.sleep(3)
        later = json.loads(sh("docker", "inspect", "brief").stdout)[0]["State"]["Running"]
        sh("docker", "rm", "--force", "brief")
        print(f"of 150 stops: listed after it {listed} times, running after it {running} times, running 3 s after the last: {later}")

    def test_5c_a_new_move_waits_for_the_last_ones_recovery(self):
        """Try again at once, as the last move is killed and still being recovered: never refused for what that does."""
        self.start(self.next())
        while '"phase": "switching"' not in root("cat", f"{STATE}/journal.json", check=False).stdout:
            self.assertIn(root("systemctl", "is-active", UNIT, check=False).stdout.strip(), ("active", "activating"))
            time.sleep(0.02)
        root("systemctl", "kill", "--signal=KILL", f"{UNIT}.service")
        said, _ = self.step("move")
        self.assertEqual(said["state"], "moved")
        self.settled(PLACED)
        self.assertEqual(self.step("move", "", number=self.next())[0]["state"], "moved")
        self.settled(SYSTEM)
        self.step("discard", "", number=self.number)
        self.step("discard", number=self.number - 1)

    def test_6_without_room_nothing_stops(self):
        started = sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "postgres").stdout
        root("fallocate", "-l", "9G", f"/srv/{VOLUME}/filler")
        self.next()
        for step in ("check", "copy", "move"):
            said, _ = self.step(step, check=False)
            self.assertEqual(said["state"], "refused")
            self.assertIn(f"Not enough free disk on {VOLUME}", said["why"])
        root("rm", f"/srv/{VOLUME}/filler")
        self.assertEqual(sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "postgres").stdout, started)
        self.settled(SYSTEM)

    def cancelled(self, state):
        """A cancel, of a move to the volume: every step says state, and nothing is copied, stopped or started."""
        def stands():
            started = [sh("docker", "inspect", "--format", "{{.Id}} {{.State.StartedAt}} {{.RestartCount}}", name).stdout for name in ("postgres", "web")]
            return started, sorted(root("find", "/opt/postgres", f"/srv/{VOLUME}", "-maxdepth", "2", "-not", "-path", "*/data/*").stdout.split()), (COMPOSE / "postgres.yml").read_text()

        was, rows = stands(), self.rows()
        for step, says in state.items():
            said, _ = self.step(step, "", number=self.number + 50, check=False, postgres_move_stays=True)
            self.assertEqual(said["state"], says, step)
            self.assertEqual(stands(), was, step)
            self.assertFalse(there(f"{STATE}/journal.json"))
        self.assertGreater(self.rows(), rows, "the app wrote all the while")
        return said

    def test_6b_a_cancel_with_the_data_on_the_old_disk_touches_nothing(self):
        self.assertEqual(self.where(), SYSTEM)
        self.cancelled({"check": "moved", "copy": "moved", "move": "moved"})
        self.settled(SYSTEM)

    def test_6c_a_cancel_stops_nothing_and_drops_the_first_copy_that_was_left(self):
        left = self.next()
        self.step("copy")  # and then nobody goes on with it
        self.assertTrue(there(f"{PLACED}.moving-{left}/pgdata/PG_VERSION"))
        started = sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "postgres", "web").stdout
        self.next()
        for step in ("check", "copy", "move"):
            said, doing = self.step(step, "", postgres_move_stays=True)
            self.assertEqual((said["state"], doing), ("moved", []))
        self.assertEqual(said["left"], [])
        self.assertFalse(there(f"{PLACED}.moving-{left}"))
        self.assertEqual(sh("docker", "inspect", "--format", "{{.State.StartedAt}}", "postgres", "web").stdout, started)
        self.settled(SYSTEM)
        self.assertEqual(self.step("discard", number=left)[0]["state"], "discarded")  # no move is in the way

    def test_7_after_all_that_it_still_moves(self):
        self.next()
        self.step("copy")
        self.assertEqual(self.step("move")[0]["state"], "moved")
        self.settled(PLACED)
        self.archived()
        self.replayed()

    def test_7b_a_cancel_with_the_data_on_the_new_disk_says_so_and_touches_nothing(self):
        self.assertEqual(self.where(), PLACED)
        said = self.cancelled({"check": "ready", "copy": "elsewhere", "move": "elsewhere"})
        self.assertIn(f"is in {PLACED}", said["why"])
        self.settled(PLACED)

    def test_8_the_stop_goes_with_what_changed_and_not_with_how_much_there_is(self):
        self.step("discard", number=self.number)
        # Its files have no WAL, and stay as they are from here on.
        self.psql("CREATE UNLOGGED TABLE bulk AS SELECT g, repeat(md5(g::text), 30) AS t FROM generate_series(1, 3300000) g; CHECKPOINT")
        time.sleep(150)  # what is younger than the script's margin is compared again
        number = self.next()
        began = time.time()
        self.step("copy", "")
        copied = time.time() - began
        moved, _ = self.step("move", "")
        self.assertEqual(moved["state"], "moved")
        print(f"{moved['bytes'] / 1e9:.1f} GB: copied and compared in {copied:.0f} s while it ran, stopped for {moved['seconds']} s")
        self.assertGreater(moved["bytes"], 3e9)
        self.assertLess(moved["seconds"], 12)
        self.assertEqual(self.psql("SELECT count(*) FROM bulk"), "3300000")
        self.settled(SYSTEM)
        root("test", "-d", f"{PLACED}.moved-{number}")

    def test_9_a_container_that_removes_itself_is_waited_for_and_never_stopped(self):
        self.step("discard", "", number=self.number)
        self.psql("DROP TABLE bulk")
        self.next()
        sh("docker", "run", "--detach", "--rm", "--name", "dump", "--network", "postgres_postgres_net", "--volume", "/tmp:/out", "postgres:17", "sh", "-c", "sleep 100; echo done > /out/dumped")
        self.assertEqual(self.step("check")[0]["waits_for"], ["dump (postgres:17)"])
        self.step("copy")
        self.assertEqual(self.step("move")[0]["state"], "moved")
        self.assertEqual(root("cat", "/tmp/dumped").stdout, "done\n")
        self.settled(PLACED)


def main(part=None):
    """The part's tests, or all of them. A part that isn't one stops here. No tests at all, or one left out, isn't a pass."""
    names = PARTS[part] if part else unittest.TestLoader().getTestCaseNames(RealMoveTest)
    done = unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite(RealMoveTest(name) for name in names))
    return 0 if names and done.wasSuccessful() and not done.skipped and done.testsRun == len(names) else 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
