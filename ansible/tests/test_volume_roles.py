"""The postgres and docker roles' guards for a data path placed on a volume (VOLUME-ROLES, review of #354): the volume's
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

    def test_looks_for_clusters_at_the_catalogs_places_but_its_own(self):
        argv = task("postgres", "Look for a cluster where its data isn't")["ansible.builtin.command"]["argv"]
        self.assertEqual([templar("postgres", **PLACED).template(trust_as_template(a)) for a in argv[4:]], ["/opt/postgres/data", "postgresql/17", "/srv/data/postgresql/17"])
        with tempfile.TemporaryDirectory() as folder:  # the script itself, its /srv under a folder of the test's own
            script = argv[2].replace("/srv/", f"{folder}/srv/")
            for cluster in ("opt/postgres/data", "srv/data/postgresql/17", "srv/old/postgresql/17"):
                (Path(folder) / cluster / "pgdata").mkdir(parents=True)
                (Path(folder) / cluster / "pgdata/PG_VERSION").write_text("17\n")

            def found(own):
                result = subprocess.run(["sh", "-c", script, "sh", f"{folder}/opt/postgres/data", "postgresql/17", f"{folder}/{own}"], capture_output=True, text=True, check=True)
                return sorted(line.removeprefix(folder + "/") for line in result.stdout.splitlines())

            self.assertEqual(found("srv/data/postgresql/17"), ["opt/postgres/data", "srv/old/postgresql/17"])
            self.assertEqual(found("opt/postgres/data"), ["srv/data/postgresql/17", "srv/old/postgresql/17"])

    def test_docker_starts_only_once_its_volume_is_mounted(self):
        dropin = task("postgres", "Start Docker only once PostgreSQL's volume is mounted")
        self.assertEqual(dropin["ansible.builtin.copy"]["dest"], "/etc/systemd/system/docker.service.d/opw-postgres-volume.conf")
        self.assertIn("RequiresMountsFor=/srv/data\n", templar("postgres", **PLACED).template(trust_as_template(dropin["ansible.builtin.copy"]["content"])))
        self.assertEqual(dropin["when"], "postgres_data_volume is defined")
        self.assertEqual(dropin["notify"], "Read Docker's unit again")
        handler = yaml.safe_load((ROOT / "roles/postgres/handlers/main.yml").read_text())[0]
        self.assertEqual((handler["name"], handler["ansible.builtin.systemd_service"]), ("Read Docker's unit again", {"daemon_reload": True}))


class DockerTest(unittest.TestCase):
    PLACED = {"docker_data_root_volume": "data", "docker_data_root_volume_path": "/srv/data/docker"}

    def test_its_volume_must_be_mounted_from_its_label_at_the_catalogs_path_before_docker_is_installed(self):
        name = "Stop unless the volume is mounted and Docker isn't installed elsewhere"
        fresh = {"docker_volume_mounted": MOUNTED, "docker_installed": {"stat": {"exists": False}}, "docker_daemon_json": {"failed": True}}
        self.assertTrue(passes("docker", name, **fresh, **self.PLACED))
        self.assertFalse(passes("docker", name, **dict(fresh, docker_volume_mounted={"rc": 1}), **self.PLACED))
        self.assertFalse(passes("docker", name, instance_volumes_refused="refused", **fresh, **self.PLACED))
        self.assertFalse(passes("docker", name, **fresh, **dict(self.PLACED, docker_data_root_volume_path="/srv/data/other")))
        installed = dict(fresh, docker_installed={"stat": {"exists": True}})
        self.assertFalse(passes("docker", name, **installed, **self.PLACED))
        self.assertTrue(passes("docker", name, **dict(installed, docker_daemon_json=slurped('{"data-root": "/srv/data/docker"}')), **self.PLACED))

    def test_not_placed_its_data_root_must_be_the_system_disks(self):
        name = "Stop if Docker's data root is on a volume it wasn't placed on"
        self.assertTrue(passes("docker", name, docker_daemon_json={"failed": True}))
        self.assertTrue(passes("docker", name, docker_daemon_json=slurped('{"log-driver": "local"}')))
        self.assertTrue(passes("docker", name, docker_daemon_json=slurped('{"data-root": "/var/lib/docker"}')))
        self.assertFalse(passes("docker", name, docker_daemon_json=slurped('{"data-root": "/srv/data/docker"}')))

    def test_placed_it_keeps_its_own_image_store_and_other_settings(self):
        settings = templar("docker", docker_daemon_json=slurped('{"log-driver": "local", "features": {"buildkit": true}}'), **self.PLACED) \
            .template(trust_as_template("{{ docker_placed_settings | to_json }}"))
        self.assertEqual(json.loads(settings) if isinstance(settings, str) else settings,
                         {"log-driver": "local", "data-root": "/srv/data/docker", "features": {"buildkit": True, "containerd-snapshotter": False}})

    def test_docker_starts_only_once_its_volume_is_mounted(self):
        dropin = task("docker", "Start Docker only once its volume is mounted")["ansible.builtin.copy"]
        self.assertIn("RequiresMountsFor=/srv/data\n", templar("docker", **self.PLACED).template(trust_as_template(dropin["content"])))
        argv = task("docker", "Check its volume is mounted")["ansible.builtin.command"]["argv"]
        self.assertEqual([templar("docker", **self.PLACED).template(trust_as_template(a)) for a in argv], ["findmnt", "-rn", "-S", "LABEL=opw-data", "--mountpoint", "/srv/data"])


if __name__ == "__main__":
    unittest.main()
