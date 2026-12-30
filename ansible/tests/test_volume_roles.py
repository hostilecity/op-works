"""The postgres, docker and plausible roles' guards for a data path placed on a volume (VOLUME-ROLES, review of #354): the volume's
own filesystem mounted, the path the catalog says, data that stays where its install put it, Docker's own image store,
and the boot ordering. The roles' conditions and contents are evaluated as Ansible would, with stand-in results; nothing
here touches this machine."""
import base64
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.plugins.loader import init_plugin_loader
from ansible.template import Templar, trust_as_template

init_plugin_loader()
ROOT = Path(__file__).resolve().parent.parent


def flat(items):
    for task in items:
        yield task
        yield from flat(task.get("block", []))


def task(role, name):
    return next(t for t in flat(yaml.safe_load((ROOT / "roles" / role / "tasks/main.yml").read_text())) if t.get("name") == name)


def role_vars(role):
    found = {}
    for kind in ("defaults", "vars"):
        path = ROOT / "roles" / role / kind / "main.yml"
        if path.exists():
            found.update({name: trust_as_template(value) if isinstance(value, str) else value for name, value in (yaml.safe_load(path.read_text()) or {}).items()})
    return {**found, "role_path": str(ROOT / "roles" / role)}


def templar(role, the_task=None, **variables):
    found = {**role_vars(role), **variables}
    found.update({name: trust_as_template(value) for name, value in (the_task or {}).get("vars", {}).items()})
    return Templar(loader=DataLoader(), variables=found)


def passes(role, name, **variables):
    the_task = task(role, name)
    templating = templar(role, the_task, **variables)
    return all(templating.evaluate_conditional(trust_as_template(c)) for c in the_task["ansible.builtin.assert"]["that"])


def slurped(text):
    return {"content": base64.b64encode(text.encode()).decode()}


MOUNTED = {"rc": 0}
PLACED = {"postgres_data_volume": "data", "postgres_data_volume_path": "/srv/data/postgresql/17"}


class PostgresTest(unittest.TestCase):
    def test_its_volume_must_be_mounted_from_its_label_at_the_catalogs_path(self):
        argv = task("postgres", "Check its volume is mounted")["ansible.builtin.command"]["argv"]
        self.assertEqual([templar("postgres", **PLACED).template(trust_as_template(a)) for a in argv],
                         ["findmnt", "-rn", "-S", "LABEL=opw-data", "--mountpoint", "/srv/data"])
        name = "Stop if its volume isn't mounted, or its path isn't the catalog's"
        self.assertTrue(passes("postgres", name, postgres_volume_mounted=MOUNTED, **PLACED))
        self.assertFalse(passes("postgres", name, postgres_volume_mounted={"rc": 1}, **PLACED))
        self.assertFalse(passes("postgres", name, postgres_volume_mounted=MOUNTED, instance_volumes_refused="volume_units isn't as the console writes it", **PLACED))
        self.assertFalse(passes("postgres", name, postgres_volume_mounted=MOUNTED, **dict(PLACED, postgres_data_volume_path="/srv/data/postgresql")))
        self.assertFalse(passes("postgres", name, postgres_volume_mounted=MOUNTED, **dict(PLACED, postgres_data_volume="Data")))

    def test_its_data_dir_is_the_catalogs_default_unless_placed(self):
        self.assertEqual(templar("postgres").template(trust_as_template("{{ postgres_data_dir }}")), "/opt/postgres/data")
        self.assertEqual(templar("postgres", **PLACED).template(trust_as_template("{{ postgres_data_dir }}")), "/srv/data/postgresql/17")

    def test_the_folder_of_its_password_file_is_made_wherever_its_data_is(self):
        made, wrote = task("postgres", "Create the folder of its password file"), task("postgres", "Make the password file")
        for placed in ({}, PLACED):
            path = templar("postgres", **placed).template(trust_as_template(made["ansible.builtin.file"]["path"]))
            self.assertEqual(path, str(Path(wrote["ansible.builtin.command"]["creates"]).parent))
        self.assertEqual(made["when"], "not postgres_password_folder.stat.exists")  # one that is there is left as it is

    def test_refuses_data_that_is_somewhere_else_already(self):
        name = "Stop if PostgreSQL's data is somewhere else already"
        none = {"stdout_lines": []}
        compose = "services:\n  postgres:\n    volumes:\n      - type: bind\n        source: {}\n        target: /var/lib/postgresql/data\n      - type: bind\n        source: /opt/postgres/.pgpass\n        target: /run/pgpass\n"
        self.assertTrue(passes("postgres", name, postgres_other_clusters=none, postgres_deployed_compose={"failed": True}, **PLACED))
        self.assertTrue(passes("postgres", name, postgres_other_clusters=none, postgres_deployed_compose=slurped(compose.format("/srv/data/postgresql/17")), **PLACED))
        # Installed on the system disk before, then removed and installed again on a volume, or the other way round.
        self.assertFalse(passes("postgres", name, postgres_other_clusters=none, postgres_deployed_compose=slurped(compose.format("/opt/postgres/data")), **PLACED))
        self.assertFalse(passes("postgres", name, postgres_other_clusters={"stdout_lines": ["/opt/postgres/data"]}, postgres_deployed_compose={"failed": True}, **PLACED))
        self.assertFalse(passes("postgres", name, postgres_other_clusters={"stdout_lines": ["/srv/old/postgresql/17"]}, postgres_deployed_compose=slurped(compose.format("/opt/postgres/data"))))
        self.assertTrue(passes("postgres", name, postgres_other_clusters=none, postgres_deployed_compose=slurped(compose.format("/opt/postgres/data"))))
        # A compose file this role can't read its data directory from: refused, whichever the data directory.
        for text in ("services:\n  postgres:\n    volumes:\n      - /opt/postgres/data:/var/lib/postgresql/data\n",
                     "services:\n  other: {}\n", "{}\n", "services:\n  postgres:\n    volumes:\n      - type: bind\n        target: /var/lib/postgresql/data\n"):
            with self.subTest(text):
                self.assertFalse(passes("postgres", name, postgres_other_clusters=none, postgres_deployed_compose=slurped(text)))
                self.assertFalse(passes("postgres", name, postgres_other_clusters=none, postgres_deployed_compose=slurped(text), **PLACED))
        the_task = task("postgres", name)
        message = templar("postgres", the_task, postgres_other_clusters=none, postgres_deployed_compose=slurped("{}\n")).template(trust_as_template(the_task["ansible.builtin.assert"]["fail_msg"]))
        self.assertIn("binds no data directory at /var/lib/postgresql/data", message)
        message = templar("postgres", the_task, postgres_other_clusters=none, postgres_deployed_compose=slurped(compose.format("/opt/postgres/data")), **PLACED) \
            .template(trust_as_template(the_task["ansible.builtin.assert"]["fail_msg"]))
        self.assertIn("PostgreSQL's data is already at /opt/postgres/data, not /srv/data/postgresql/17", message)

    def test_looks_for_clusters_at_the_catalogs_places_but_its_own(self):
        argv = task("postgres", "Look for a cluster where its data isn't")["ansible.builtin.command"]["argv"]
        self.assertEqual([templar("postgres", **PLACED).template(trust_as_template(a)) for a in argv[4:]], ["/opt/postgres/data", "postgresql", "/srv/data/postgresql/17"])
        with tempfile.TemporaryDirectory() as folder:  # the script itself, its /srv under a folder of the test's own
            script = argv[2].replace("/srv/", f"{folder}/srv/")
            # Any major version's folder counts, so a cluster of one the catalog had before stays seen.
            for cluster in ("opt/postgres/data", "srv/data/postgresql/17", "srv/old/postgresql/16",
                            # What a move kept or was copying (MOUNT-MOVE), and a copy put aside by hand: none is a live cluster's place.
                            "srv/old/postgresql/17.moved-812", "srv/data/postgresql/17.moving-9", "opt/postgres/data.moved-7", "opt/postgres/data.before-volume"):
                (Path(folder) / cluster / "pgdata").mkdir(parents=True)
                (Path(folder) / cluster / "pgdata/PG_VERSION").write_text("17\n")

            def found(own):
                result = subprocess.run(["sh", "-c", script, "sh", f"{folder}/opt/postgres/data", "postgresql", f"{folder}/{own}"], capture_output=True, text=True, check=True)
                return sorted(line.removeprefix(folder + "/") for line in result.stdout.splitlines())

            self.assertEqual(found("srv/data/postgresql/17"), ["opt/postgres/data", "srv/old/postgresql/16"])
            self.assertEqual(found("opt/postgres/data"), ["srv/data/postgresql/17", "srv/old/postgresql/16"])

    def test_docker_starts_only_once_its_volume_is_mounted(self):
        dropin = task("postgres", "Start Docker only once PostgreSQL's volume is mounted")
        self.assertEqual(dropin["ansible.builtin.template"]["dest"], "/etc/systemd/system/docker.service.d/opw-postgres-volume.conf")
        text = (ROOT / "roles/postgres/templates" / dropin["ansible.builtin.template"]["src"]).read_text()
        self.assertIn("RequiresMountsFor=/srv/data\n", templar("postgres", **PLACED).template(trust_as_template(text)))
        self.assertEqual(dropin["when"], "postgres_data_volume is defined")
        self.assertEqual(dropin["notify"], "Read Docker's unit again")
        # On the system disk it waits for none (MOUNT-MOVE).
        gone = task("postgres", "Don't have Docker wait for a volume PostgreSQL's data isn't on")
        self.assertEqual(gone["ansible.builtin.file"], {"path": dropin["ansible.builtin.template"]["dest"], "state": "absent"})
        self.assertEqual((gone["when"], gone["notify"]), ("postgres_data_volume is not defined", "Read Docker's unit again"))
        handler = yaml.safe_load((ROOT / "roles/postgres/handlers/main.yml").read_text())[0]
        self.assertEqual((handler["name"], handler["ansible.builtin.systemd_service"]), ("Read Docker's unit again", {"daemon_reload": True}))


def settings(text):
    """The result of the role's "Read Docker's settings" for a daemon.json that the script read as valid."""
    return {"rc": 0, "stdout": json.dumps(json.loads(text))}


NO_SETTINGS = {"rc": 0, "stdout": "{}"}


class DockerTest(unittest.TestCase):
    PLACED = {"docker_data_root_volume": "data", "docker_data_root_volume_path": "/srv/data/docker"}
    INSTALLED = {"docker_installed": {"stat": {"exists": True}}, "docker_driver": {"rc": 0, "stdout": "overlay2\n"}}
    MINE = '{"data-root": "/srv/data/docker", "features": {"containerd-snapshotter": false}}'

    def test_reads_daemon_json_and_says_when_it_isnt_valid(self):
        argv = task("docker", "Read Docker's settings")["ansible.builtin.command"]["argv"]
        script = templar("docker").template(trust_as_template(argv[2]))
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "daemon.json"

            def read():
                return subprocess.run(["python3", "-I", "-c", script, str(path)], capture_output=True, text=True)

            self.assertEqual((read().returncode, read().stdout), (0, "{}\n"))  # no file: no settings
            path.write_text('{"data-root": "/var/lib/docker/", "log-driver": "local"}')
            self.assertEqual(json.loads(read().stdout), {"data-root": "/var/lib/docker/", "log-driver": "local"})
            for text in ('{"data-root": ', "[]", ""):
                path.write_text(text)
                self.assertNotEqual(read().returncode, 0, text)
                self.assertNotEqual(read().stderr, "", text)
        name = "Stop if Docker's settings can't be read"
        self.assertTrue(passes("docker", name, docker_daemon_json=NO_SETTINGS))
        self.assertFalse(passes("docker", name, docker_daemon_json={"rc": 1, "stdout": "", "stderr": "Expecting value: line 1 column 1"}))
        the_task = task("docker", name)
        message = templar("docker", the_task, docker_daemon_json={"rc": 1, "stdout": "", "stderr": "Expecting value: line 1 column 1\n"}) \
            .template(trust_as_template(the_task["ansible.builtin.assert"]["fail_msg"]))
        self.assertIn("/etc/docker/daemon.json isn't valid JSON, or isn't an object (Expecting value: line 1 column 1)", message)

    def test_its_volume_must_be_mounted_from_its_label_at_the_catalogs_path(self):
        name = "Stop unless the volume is mounted at the catalog's path"
        fresh = {"docker_volume_mounted": MOUNTED}
        self.assertTrue(passes("docker", name, **fresh, **self.PLACED))
        self.assertFalse(passes("docker", name, **dict(fresh, docker_volume_mounted={"rc": 1}), **self.PLACED))
        self.assertFalse(passes("docker", name, instance_volumes_refused="refused", **fresh, **self.PLACED))
        self.assertFalse(passes("docker", name, **fresh, **dict(self.PLACED, docker_data_root_volume_path="/srv/data/other")))
        self.assertFalse(passes("docker", name, **fresh, **dict(self.PLACED, docker_data_root_volume="Data")))

    # Review of d8552d40: an installed Docker is never switched to its own image store, nor restarted for it.
    def test_an_installed_docker_must_be_placed_already_with_its_own_image_store(self):
        name = "Stop if the installed Docker's data isn't where it was placed, or isn't in its own store"
        self.assertEqual(task("docker", name)["when"], "docker_installed.stat.exists")
        self.assertTrue(passes("docker", name, docker_daemon_json=settings(self.MINE), **self.INSTALLED, **self.PLACED))
        self.assertTrue(passes("docker", name, docker_daemon_json=settings(self.MINE.replace("docker\"", "docker/\"")), **self.INSTALLED, **self.PLACED))
        self.assertTrue(passes("docker", name, docker_daemon_json=settings(self.MINE), **dict(self.INSTALLED, docker_driver={"rc": 1, "stdout": ""}), **self.PLACED))
        for text, driver, why in [('{"data-root": "/srv/data/docker"}', "overlay2", "the store not turned off (Engine 29's default)"),
                                  (self.MINE.replace("false", "true"), "overlay2", "containerd's store on"),
                                  (self.MINE.replace("false", '"false"'), "overlay2", "a string, not false"),
                                  (self.MINE, "overlayfs", "containerd's snapshotter in use"),
                                  ('{"features": {"containerd-snapshotter": false}}', "overlay2", "its data on the system disk"),
                                  (self.MINE.replace("/srv/data/docker", "/srv/old/docker"), "overlay2", "another volume")]:
            with self.subTest(why):
                self.assertFalse(passes("docker", name, docker_daemon_json=settings(text), **dict(self.INSTALLED, docker_driver={"rc": 0, "stdout": driver}), **self.PLACED))
        the_task = task("docker", name)
        message = templar("docker", the_task, docker_daemon_json=settings('{"data-root": "/srv/data/docker"}'), **self.INSTALLED, **self.PLACED) \
            .template(trust_as_template(the_task["ansible.builtin.assert"]["fail_msg"]))
        self.assertIn("containerd's image store is not turned off in /etc/docker/daemon.json", message)
        self.assertIn("Nothing was changed, and Docker wasn't restarted.", message)
        argv = task("docker", "Read the storage driver of the installed Docker")["ansible.builtin.command"]["argv"]
        self.assertEqual([templar("docker").template(trust_as_template(a)) for a in argv], ["docker", "info", "--format", "{{.Driver}}"])

    def test_its_settings_are_written_only_before_its_first_install(self):
        write = task("docker", "Set Docker's data root, and its own image store, before its first install")
        self.assertEqual((write["when"], write["notify"]), ("not docker_installed.stat.exists", "Restart Docker"))
        dropin = task("docker", "Start Docker only once its volume is mounted")
        self.assertEqual(dropin["notify"], "Reload systemd")  # read for the next boot, never a restart
        handlers = [h["name"] for h in yaml.safe_load((ROOT / "roles/docker/handlers/main.yml").read_text())]
        self.assertEqual(handlers, ["Reload systemd", "Restart Docker"])

    def test_a_fresh_placed_install_refuses_data_left_on_the_system_disk(self):
        look = task("docker", "Look for data of a Docker or containerd that was here before")
        self.assertEqual(look["when"], "not docker_installed.stat.exists")
        argv = look["ansible.builtin.command"]["argv"]
        self.assertEqual(argv[4:], ["/var/lib/docker", "/var/lib/containerd"])
        with tempfile.TemporaryDirectory() as folder:
            docker, containerd = Path(folder) / "docker", Path(folder) / "containerd"

            def found():
                return subprocess.run(["sh", "-c", argv[2], "sh", str(docker), str(containerd)], capture_output=True, text=True, check=True).stdout.splitlines()

            self.assertEqual(found(), [])  # neither there
            docker.mkdir()
            self.assertEqual(found(), [])  # an empty folder
            containerd.mkdir()
            (containerd / "io.containerd.content.v1.content").mkdir()
            self.assertEqual(found(), [str(containerd)])
            (docker / "overlay2").mkdir()
            self.assertEqual(found(), [str(docker), str(containerd)])
        name = "Stop if a Docker or containerd left data on the system disk"
        self.assertEqual(task("docker", name)["when"], "not docker_installed.stat.exists")
        self.assertTrue(passes("docker", name, docker_left_data={"stdout_lines": []}))
        self.assertFalse(passes("docker", name, docker_left_data={"stdout_lines": ["/var/lib/containerd"]}))

    # Review of d8552d40: not placed, only a data root on a volume is refused, as written by hand or by a placed install.
    def test_not_placed_its_data_root_must_not_be_on_a_volume(self):
        name = "Stop if Docker's data root is on a volume it wasn't placed on"
        for text in ("{}", '{"log-driver": "local"}', '{"data-root": "/var/lib/docker"}', '{"data-root": "/var/lib/docker/"}',
                     '{"data-root": "/data/docker"}', '{"data-root": "/srvdata/docker"}', '{"data-root": ""}'):
            with self.subTest(text):
                self.assertTrue(passes("docker", name, docker_daemon_json=settings(text)))
        for text in ('{"data-root": "/srv/data/docker"}', '{"data-root": "/srv/data/docker/"}', '{"data-root": "//srv//data/docker"}', '{"data-root": "/srv"}'):
            with self.subTest(text):
                self.assertFalse(passes("docker", name, docker_daemon_json=settings(text)))

    def test_its_data_root_is_normalised(self):
        for text, root in [("{}", "/var/lib/docker"), ('{"data-root": "/var/lib/docker/"}', "/var/lib/docker"),
                           ('{"data-root": "//srv//data/docker//"}', "/srv/data/docker"), ('{"data-root": "/"}', "/")]:
            with self.subTest(text):
                self.assertEqual(templar("docker", docker_daemon_json=settings(text)).template(trust_as_template("{{ docker_data_root }}")), root)

    def test_placed_it_keeps_its_own_image_store_and_other_settings(self):
        placed = templar("docker", docker_daemon_json=settings('{"log-driver": "local", "features": {"buildkit": true}}'), **self.PLACED) \
            .template(trust_as_template("{{ docker_placed_settings | to_json }}"))
        self.assertEqual(json.loads(placed) if isinstance(placed, str) else placed,
                         {"log-driver": "local", "data-root": "/srv/data/docker", "features": {"buildkit": True, "containerd-snapshotter": False}})

    def test_docker_starts_only_once_its_volume_is_mounted(self):
        dropin = task("docker", "Start Docker only once its volume is mounted")["ansible.builtin.copy"]
        self.assertIn("RequiresMountsFor=/srv/data\n", templar("docker", **self.PLACED).template(trust_as_template(dropin["content"])))
        argv = task("docker", "Check its volume is mounted")["ansible.builtin.command"]["argv"]
        self.assertEqual([templar("docker", **self.PLACED).template(trust_as_template(a)) for a in argv], ["findmnt", "-rn", "-S", "LABEL=opw-data", "--mountpoint", "/srv/data"])


class PlausibleTest(unittest.TestCase):
    PLACED = {"plausible_data_volume": "data", "plausible_data_volume_path": "/srv/data/plausible"}

    def test_its_volume_must_be_mounted_from_its_label_at_the_catalogs_path(self):
        argv = task("plausible", "Check its volume is mounted")["ansible.builtin.command"]["argv"]
        self.assertEqual([templar("plausible", **self.PLACED).template(trust_as_template(a)) for a in argv],
                         ["findmnt", "-rn", "-S", "LABEL=opw-data", "--mountpoint", "/srv/data"])
        name = "Stop if its volume isn't mounted, or its path isn't the catalog's"
        self.assertTrue(passes("plausible", name, plausible_volume_mounted=MOUNTED, **self.PLACED))
        self.assertFalse(passes("plausible", name, plausible_volume_mounted={"rc": 1}, **self.PLACED))
        self.assertFalse(passes("plausible", name, plausible_volume_mounted=MOUNTED, instance_volumes_refused="no", **self.PLACED))
        self.assertFalse(passes("plausible", name, plausible_volume_mounted=MOUNTED, **dict(self.PLACED, plausible_data_volume_path="/srv/data/other")))

    def test_refuses_data_that_is_somewhere_else_already(self):
        look = task("plausible", "Look for Plausible's data where it isn't")["ansible.builtin.command"]["argv"]
        self.assertEqual([templar("plausible", **self.PLACED).template(trust_as_template(a)) for a in look[4:]], ["/opt/plausible", "plausible", "/srv/data/plausible"])
        with tempfile.TemporaryDirectory() as folder:
            for place in ("opt/plausible", "srv/data/plausible"):
                (Path(folder) / place).mkdir(parents=True)
                (Path(folder) / place / "secret_key_base").write_text("x")
            (Path(folder) / "srv/logs/plausible").mkdir(parents=True)  # an empty folder isn't data

            def found(own):
                script = look[2].replace("/srv/", f"{folder}/srv/")
                return subprocess.run(["sh", "-c", script, "sh", f"{folder}/opt/plausible", "plausible", f"{folder}/{own}"], capture_output=True, text=True, check=True).stdout.splitlines()

            self.assertEqual(found("srv/data/plausible"), [f"{folder}/opt/plausible"])
            self.assertEqual(found("opt/plausible"), [f"{folder}/srv/data/plausible"])
        name = "Stop if Plausible's data is somewhere else already"
        none, absent = {"stdout_lines": []}, {"failed": True}
        compose = "services:\n  plausible_db:\n    volumes:\n      - type: bind\n        source: {}/postgres\n        target: /var/lib/postgresql/data\n"
        self.assertTrue(passes("plausible", name, plausible_elsewhere=none, plausible_deployed_compose=absent))
        self.assertTrue(passes("plausible", name, plausible_elsewhere=none, plausible_deployed_compose=slurped(compose.format("/srv/data/plausible")), **self.PLACED))
        self.assertFalse(passes("plausible", name, plausible_elsewhere={"stdout_lines": ["/opt/plausible"]}, plausible_deployed_compose=absent, **self.PLACED))
        # Its volume detached since: nothing is found on disk, but the compose file still says where the data was.
        self.assertFalse(passes("plausible", name, plausible_elsewhere=none, plausible_deployed_compose=slurped(compose.format("/srv/data/plausible"))))
        self.assertFalse(passes("plausible", name, plausible_elsewhere=none, plausible_deployed_compose=slurped("{}\n")))

    def test_never_makes_a_new_key_for_databases_that_had_one(self):
        name, here, gone = "Stop if its secret key is gone", {"stat": {"exists": True}}, {"stat": {"exists": False}}
        self.assertTrue(passes("plausible", name, plausible_secret_file=gone, plausible_found_database=gone))
        self.assertTrue(passes("plausible", name, plausible_secret_file=here, plausible_found_database=here))
        self.assertFalse(passes("plausible", name, plausible_secret_file=gone, plausible_found_database=here))

    def test_docker_starts_only_once_its_volume_is_mounted(self):
        dropin = task("plausible", "Start Docker only once Plausible's volume is mounted")
        self.assertIn("RequiresMountsFor=/srv/data\n", templar("plausible", **self.PLACED).template(trust_as_template(dropin["ansible.builtin.copy"]["content"])))
        self.assertEqual((dropin["when"], dropin["notify"]), ("plausible_data_volume is defined", "Read Docker's unit again"))

    def test_its_hostname(self):
        name = "Check the inputs (the inventory checks them too; a break-glass -e doesn't)"
        self.assertTrue(passes("plausible", name, plausible_hostname="stats.example.com"))
        self.assertTrue(passes("plausible", name))
        for bad in ("stats.example.com\n", "https://stats.example.com", "stats", "stats.example.com:8000"):
            self.assertFalse(passes("plausible", name, plausible_hostname=bad), bad)

    def compose(self, **given):
        """The compose file's services, rendered with the role's defaults as Ansible would for web.example.net."""
        loader = DataLoader()
        loader.set_basedir(str(ROOT / "roles/plausible"))
        text = (ROOT / "roles/plausible/templates/plausible-compose.yml.j2").read_text()
        variables = {**role_vars("plausible"), **self.PLACED, "inventory_hostname": "web.example.net", **given}
        return yaml.safe_load(Templar(loader=loader, variables=variables).template(trust_as_template(text)))["services"]

    def test_its_address(self):
        """https at its public hostname; without one, the instance's own name and port, over HTTP, or signing in there fails."""
        self.assertEqual(self.compose(plausible_hostname="stats.example.com")["plausible"]["environment"]["BASE_URL"], "https://stats.example.com")
        self.assertEqual(self.compose()["plausible"]["environment"]["BASE_URL"], "http://web.example.net:8000")

    def test_its_compose_file(self):
        """Only the app publishes a port, its key is a file and in no environment, and its data is all under its folder."""
        services = self.compose(plausible_hostname="stats.example.com")
        self.assertEqual({name: s.get("ports") for name, s in services.items()}, {"plausible_db": None, "plausible_events_db": None, "plausible": ["8000:8000"]})
        self.assertEqual(services["plausible"]["environment"]["BASE_URL"], "https://stats.example.com")
        self.assertNotIn("SECRET_KEY_BASE", services["plausible"]["environment"])
        self.assertEqual({v["source"] for s in services.values() for v in s["volumes"] if v["source"].startswith("/srv/")},
                         {f"/srv/data/plausible/{name}" for name in ("postgres", "clickhouse", "app", "secret_key_base")})
        self.assertRegex(services["plausible_events_db"]["labels"]["op-works.config"], r"\A[0-9a-f]{64}\Z")


if __name__ == "__main__":
    unittest.main()
