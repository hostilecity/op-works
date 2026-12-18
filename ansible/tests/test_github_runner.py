"""roles/github_runner without a Docker dependency (RUNNER-DOCKER-OPTIONAL, #296): the catalog entry needs nothing else,
the inventory takes a runner alone, and the role puts the runner's user in the docker group and installs the Docker
clean-up only when the instance's services include docker, taking both away when they don't. The tasks' conditions are
evaluated as Ansible would, and the job-completed hook runs against a folder of its own with a stand-in docker; nothing
here touches this machine's users, systemd or Docker."""
import hashlib
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.template import Templar, trust_as_template

ROOT = Path(__file__).resolve().parent.parent
ROLE = ROOT / "roles/github_runner"
sys.path.insert(0, str(ROOT))
import inventory  # noqa: E402

HOST = "runner-vm.example.net"
DOCKER_ONLY = {
    "Set the Docker clean-up's disk limit",
    "Install the Docker clean-up",
    "Run the Docker clean-up daily",
    "Start the daily clean-up's timer",
}
WITHOUT_DOCKER_ONLY = {"Look for the Docker clean-up's timer", "Stop the Docker clean-up's timer", "Remove the Docker clean-up"}
DOCKER_CLEANUP = [
    "/usr/local/lib/op-works/runner-docker-cleanup.sh",
    "/usr/local/lib/op-works/runner-disk-limit",
    "/etc/systemd/system/op-works-runner-cleanup.service",
    "/etc/systemd/system/op-works-runner-cleanup.timer",
]


def tasks():
    """The role's tasks by name, the block's flattened."""
    found = {}
    for task in yaml.safe_load((ROLE / "tasks/main.yml").read_text()):
        for inner in task.get("block", [task]):
            found[inner["name"]] = inner
    return found


def templar(services):
    """A templar for HOST as the inventory groups it with these services, with the facts the role sets first."""
    groups = {service: [HOST] for service in services}
    variables = {"inventory_hostname": HOST, "groups": groups, "github_runner_user": "runner"}
    fact = tasks()["Note whether the instance has Docker"]["ansible.builtin.set_fact"]["github_runner_docker"]
    variables["github_runner_docker"] = Templar(loader=DataLoader(), variables=variables).template(trust_as_template(fact))
    # Registered results the removal's conditions read: a timer left from when the instance had docker.
    variables["github_runner_cleanup_timer"] = {"stat": {"exists": True}}
    return Templar(loader=DataLoader(), variables=variables)


def runs(task, engine):
    """Whether Ansible would run the task: every `when` holds."""
    when = task.get("when", [])
    conditions = when if isinstance(when, list) else [when]
    return all(engine.evaluate_conditional(trust_as_template(str(condition))) for condition in conditions)


def restart_runs(groups, hook, existed=True, service="actions.runner.x.service", hook_marker=None, groups_marker=None, since=1_796_810_400):
    """Whether the role restarts the runner, given this run's changes, the markers' mtimes and the service's start."""
    task = tasks()["Restart the runner for its new hook or groups"]
    engine = templar(["github_runner"])
    markers = [{"stat": {"exists": True, "mtime": float(mtime)}} if mtime else {"stat": {"exists": False}} for mtime in (hook_marker, groups_marker)]
    started = {"stdout": f"@{since}"} if since is not None else {"skipped": True}
    variables = {**engine.available_variables, "github_runner_account": {"changed": groups}, "github_runner_hook": {"changed": hook},
                 "github_runner_existed": existed, "github_runner_service": service, "github_runner_markers": {"results": markers},
                 "github_runner_started_at": started}
    variables.update({name: trust_as_template(value) for name, value in task.get("vars", {}).items()})
    engine.available_variables = variables
    return runs(task, engine)


class CatalogTest(unittest.TestCase):
    def test_the_runner_depends_on_nothing(self):
        entry = yaml.safe_load((ROLE / "meta/console.yml").read_text())
        self.assertEqual(entry["depends_on"], [])
        self.assertNotIn("with Docker", entry["description"])

    def test_the_inventory_takes_a_runner_alone(self):
        body = "github_runner:\n  repository: hostilecity/op-works\n  labels: [op-works-ci]\n"
        header = inventory.FIRST_LINE + "# the console refuses to overwrite a changed file. Change it through the console instead.\n"
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "instance_runner.services.yml"
            path.write_text(f"{header}# checksum: sha256:{hashlib.sha256(body.encode()).hexdigest()}\n\n{body}")
            found, roles = inventory.host_vars(path, inventory.body(path), inventory.catalog())
        self.assertEqual(roles, ["github_runner"])
        self.assertEqual(found["github_runner_repository"], "hostilecity/op-works")


class RoleTest(unittest.TestCase):
    def test_docker_is_the_instances_docker_service(self):
        self.assertIs(templar(["github_runner"]).available_variables["github_runner_docker"], False)
        self.assertIs(templar(["docker", "github_runner"]).available_variables["github_runner_docker"], True)
        # Another host in the docker group doesn't count.
        other = Templar(loader=DataLoader(), variables={"inventory_hostname": HOST, "groups": {"docker": ["web.example.net"]}})
        fact = tasks()["Note whether the instance has Docker"]["ansible.builtin.set_fact"]["github_runner_docker"]
        self.assertIs(other.template(trust_as_template(fact)), False)

    def test_a_runner_alone_has_no_docker_group_and_no_docker_clean_up(self):
        engine = templar(["github_runner"])
        found = tasks()
        user = found["Create the runner's user"]["ansible.builtin.user"]
        self.assertEqual(engine.template(trust_as_template(user["groups"])), [])
        self.assertIs(user["append"], False) # the whole list: a user that was in the docker group leaves it
        for name in DOCKER_ONLY:
            self.assertFalse(runs(found[name], engine), name)
        for name in WITHOUT_DOCKER_ONLY:
            self.assertTrue(runs(found[name], engine), name)
        self.assertEqual(found["Remove the Docker clean-up"]["loop"], DOCKER_CLEANUP)
        self.assertEqual(found["Remove the Docker clean-up"]["notify"], "Reload systemd")
        # The hook stays, so the runner's .env never changes with docker and the runner isn't restarted for it.
        for name in ("Install the job-completed clean-up", "Run the clean-up after every job", "Make the clean-up's lock file"):
            self.assertTrue(runs(found[name], engine), name)

    def test_a_runner_with_docker_joins_the_group_and_gets_the_docker_clean_up(self):
        engine = templar(["docker", "github_runner"])
        found = tasks()
        self.assertEqual(engine.template(trust_as_template(found["Create the runner's user"]["ansible.builtin.user"]["groups"])), ["docker"])
        for name in DOCKER_ONLY:
            self.assertTrue(runs(found[name], engine), name)
        for name in WITHOUT_DOCKER_ONLY:
            self.assertFalse(runs(found[name], engine), name)
        self.assertEqual(found["Install the Docker clean-up"]["ansible.builtin.copy"]["src"], "runner-docker-cleanup.sh")

    def test_no_timer_to_stop_on_a_runner_that_never_had_docker(self):
        engine = templar(["github_runner"])
        engine.available_variables = {**engine.available_variables, "github_runner_cleanup_timer": {"stat": {"exists": False}}}
        self.assertFalse(runs(tasks()["Stop the Docker clean-up's timer"], engine))

    def test_a_restart_a_job_held_up_is_made_by_the_next_run(self):
        """Groups changed earlier and a long job made that run's restart give up (rc 3): the marker stays newer than the
        service's start, so the next run restarts it though nothing changes in it. Once the service has started after
        the marker (that restart, or Restart runner on the tab), runs stop restarting it."""
        started = 1_796_810_400
        # The earlier run: the groups changed, the marker was touched, and the restart was refused (a job kept it busy).
        self.assertTrue(restart_runs(groups=True, hook=False, groups_marker=started + 600, since=started))
        busy = tasks()["Say the runner still has its old hook or groups"]
        self.assertIn("The role's next run restarts it", busy["ansible.builtin.debug"]["msg"])
        # The next run: nothing changes, but the marker is newer than the service's start.
        self.assertTrue(restart_runs(groups=False, hook=False, groups_marker=started + 600, since=started))
        # A hook marker left newer the same way restarts too.
        self.assertTrue(restart_runs(groups=False, hook=False, hook_marker=started + 600, since=started))
        # Started since (this restart, or the tab's Restart runner): no more restarts.
        self.assertFalse(restart_runs(groups=False, hook=False, groups_marker=started + 600, hook_marker=started - 60, since=started + 900))
        # No markers, or no start read (check mode on a new host): nothing to restart.
        self.assertFalse(restart_runs(groups=False, hook=False, since=started))
        self.assertFalse(restart_runs(groups=False, hook=False, groups_marker=started + 600, since=None))
        self.assertFalse(restart_runs(groups=False, hook=False, groups_marker=started + 600, since=started, service=""))

    def test_the_groups_marker_is_root_s_and_touched_on_a_group_change(self):
        task = tasks()["Note when the runner user's groups changed"]
        self.assertEqual(task["ansible.builtin.file"], {"path": "/usr/local/lib/op-works/runner-groups-changed", "state": "touch", "owner": "root", "group": "root", "mode": "0644"})
        self.assertEqual(task["when"], "github_runner_account is changed")
        self.assertEqual(tasks()["Read when the hook and the groups changed"]["loop"], ["runner-hook-changed", "runner-groups-changed"])

    def test_a_group_change_restarts_a_running_runner(self):
        """The listener and its jobs keep the groups they started with: a change of the user's groups restarts the
        runner (after its job), as a new hook does, so jobs lose the docker group with docker, or gain it."""
        task = tasks()["Restart the runner for its new hook or groups"]
        self.assertEqual(task["ansible.builtin.script"]["cmd"], "runner_job.sh {{ github_runner_service | quote }} {{ github_runner_user | quote }} restart")
        self.assertEqual(task["failed_when"], "github_runner_restart.rc not in [0, 3]")

        def restarts(groups, hook, existed=True, service="actions.runner.x.service"):
            return restart_runs(groups=groups, hook=hook, existed=existed, service=service)

        self.assertTrue(restarts(groups=True, hook=False))
        self.assertTrue(restarts(groups=False, hook=True))
        self.assertFalse(restarts(groups=False, hook=False))
        self.assertFalse(restarts(groups=True, hook=False, existed=False)) # a new runner starts with its groups
        self.assertFalse(restarts(groups=True, hook=False, service=""))
        self.assertEqual(tasks()["Create the runner's user"]["register"], "github_runner_account")
        busy = tasks()["Say the runner still has its old hook or groups"]
        self.assertIn("old groups", busy["ansible.builtin.debug"]["msg"])
        self.assertEqual(busy["when"], "(github_runner_restart.rc | default(0)) == 3")

    def test_the_handlers_reload_systemd(self):
        handlers = {handler["name"]: handler for handler in yaml.safe_load((ROLE / "handlers/main.yml").read_text())}
        self.assertIs(handlers["Reload systemd"]["ansible.builtin.systemd_service"]["daemon_reload"], True)


class HookTest(unittest.TestCase):
    """runner-job-completed.sh in a folder of its own: it runs the Docker clean-up only where the role installed it."""

    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.lib = self.dir / "lib"
        self.bin = self.dir / "bin"
        self.lib.mkdir()
        self.bin.mkdir()
        (self.lib / "runner-cleanup.lock").write_text("")
        (self.lib / "runner-disk-limit").write_text("80\n")
        self.calls = self.dir / "docker-calls"
        self.executable(self.bin / "docker", f'#!/bin/sh\necho "$*" >> {self.calls}\n')
        self.hook = self.lib / "runner-job-completed.sh"
        self.executable(self.hook, self.local((ROLE / "files/runner-job-completed.sh").read_text()))

    def tearDown(self):
        shutil.rmtree(self.dir)

    def local(self, text):
        return text.replace("/usr/local/lib/op-works", str(self.lib))

    def executable(self, path, text):
        path.write_text(text)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)

    def run_hook(self, *args):
        env = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}"}
        result = subprocess.run(["sh", str(self.hook), *args], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return self.calls.read_text().splitlines() if self.calls.exists() else []

    def test_without_the_docker_clean_up_the_hook_touches_no_docker(self):
        self.assertEqual(self.run_hook(), [])

    def test_with_the_docker_clean_up_the_hook_prunes_docker(self):
        self.executable(self.lib / "runner-docker-cleanup.sh", self.local((ROLE / "files/runner-docker-cleanup.sh").read_text()))
        calls = self.run_hook()
        self.assertIn("ps -aq", calls)
        self.assertIn("volume prune -af", calls)
        self.assertIn("builder prune -af --filter until=72h", calls)

    def test_the_docker_clean_up_only_from_root_s_folder(self):
        """The hook names the Docker clean-up by its absolute path in root's folder, never one in the runner's folder."""
        hook = (ROLE / "files/runner-job-completed.sh").read_text()
        self.assertIn("[ -x /usr/local/lib/op-works/runner-docker-cleanup.sh ]", hook)
        commands = [line for line in hook.splitlines() if not line.lstrip().startswith("#")]
        self.assertFalse([line for line in commands if line.lstrip().startswith("docker ")])


if __name__ == "__main__":
    unittest.main()
