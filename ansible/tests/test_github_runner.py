"""roles/github_runner (#50; RUNNER-DOCKER-OPTIONAL, #296; RUNNER-REGISTRATION-SCOPE): a count of runners registered to
one target, an organization or one repository, with one shared user and the #312 protections for each runner. The
multi-runner logic (filter_plugins/github_runner.py) is tested as Python; the tasks' conditions and the plays'
expressions are evaluated as Ansible would; runner_job.sh and the job-completed hook run against stand-ins for systemd,
pgrep and docker in folders of their own. Nothing here touches this machine's users, systemd or Docker."""
import base64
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
from ansible.plugins.loader import filter_loader, init_plugin_loader
from ansible.template import Templar, trust_as_template

ROOT = Path(__file__).resolve().parent.parent
ROLE = ROOT / "roles/github_runner"
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "filter_plugins"))
init_plugin_loader()
filter_loader.add_directory(str(ROOT / "filter_plugins"))
import github_runner  # noqa: E402
import inventory  # noqa: E402

HOST = "runner-vm.example.net"
DOCKER_ONLY = {
    "Set the Docker clean-up's disk limit",
    "Install the Docker clean-up",
    "Run the Docker clean-up daily",
    "Start the daily clean-up's timer",
}
WITHOUT_DOCKER_ONLY = {"Stop the Docker clean-up's timer", "Remove the Docker clean-up"}
DOCKER_CLEANUP = [
    "/usr/local/lib/op-works/runner-docker-cleanup.sh",
    "/usr/local/lib/op-works/runner-disk-limit",
    "/etc/systemd/system/op-works-runner-cleanup.service",
    "/etc/systemd/system/op-works-runner-cleanup.timer",
]
UNITS = [
    "actions.runner.runner-1.service enabled enabled",
    "actions.runner.runner-2.service enabled enabled",
    "actions.runner.runner-10.service disabled enabled",
    "ssh.service enabled enabled",
]


def b64(text):
    return base64.b64encode(text.encode()).decode()


def tasks(file="main.yml"):
    """A task file's tasks by name, blocks flattened."""
    found = {}
    for task in yaml.safe_load((ROLE / "tasks" / file).read_text()):
        for inner in task.get("block", [task]):
            found[inner["name"]] = inner
    return found


def play_tasks(file):
    return {task["name"]: task for task in yaml.safe_load((ROOT / file).read_text())[0]["tasks"]}


def engine(variables):
    return Templar(loader=DataLoader(), variables=variables)


def render(variables, text):
    return engine(variables).template(trust_as_template(text))


def templar(services, **extra):
    """A templar for HOST as the inventory groups it with these services, with the facts the role sets first."""
    groups = {service: [HOST] for service in services}
    variables = {"inventory_hostname": HOST, "instance_name": "runner", "groups": groups, "github_runner_user": "runner",
                 "github_runner_target": "org:example-org", "github_runner_runners": 3, "github_runner_labels": ["deploy"],
                 "github_runner_home": "/opt/actions-runner", "github_runner_records": "/usr/local/lib/op-works/github-runner", **extra}
    facts = tasks()["Note whether the instance has Docker, and the runners' names"]["ansible.builtin.set_fact"]
    for name, value in facts.items():
        variables[name] = render(variables, value)
    # Registered results the removal's conditions read: a timer left from when the instance had docker.
    variables.setdefault("github_runner_cleanup_timer", {"stat": {"exists": True}})
    variables.setdefault("github_runner_records_folder", {"stat": {"exists": True}})
    variables.setdefault("ansible_check_mode", False)
    variables.setdefault("github_runner_group_later", False)
    return engine(variables)


def runs(task, templating):
    """Whether Ansible would run the task: every `when` holds."""
    when = task.get("when", [])
    conditions = when if isinstance(when, list) else [when]
    return all(templating.evaluate_conditional(trust_as_template(str(condition))) for condition in conditions)


def with_vars(templating, task, **variables):
    found = {**templating.available_variables, **variables}
    found.update({name: trust_as_template(value) for name, value in task.get("vars", {}).items()})
    templating.available_variables = found
    return templating


class FilterTest(unittest.TestCase):
    """The multi-runner logic: names, the target's URL, the role's own units, records and what each runner needs."""

    def test_names_are_the_instance_and_a_number(self):
        self.assertEqual(github_runner.runner_names("runner", 3), ["runner-1", "runner-2", "runner-3"])
        self.assertEqual(github_runner.runner_names("ci-box", "1"), ["ci-box-1"])
        for instance, count in (("runner", 0), ("runner", 21), ("Runner", 1), ("", 1)):
            with self.assertRaises(ValueError):
                github_runner.runner_names(instance, count)
        self.assertEqual(github_runner.runner_number("ci-box-12"), 12)
        self.assertEqual(github_runner.runner_unit("runner-2"), "actions.runner.runner-2.service")

    def test_one_target_an_organization_or_one_repository(self):
        self.assertEqual(github_runner.runner_url("org:example-org"), "https://github.com/example-org")
        self.assertEqual(github_runner.runner_url("repo:jane-doe/side-project"), "https://github.com/jane-doe/side-project")
        for target in ("example-org", "org:example-org/web-app", "repo:example-org", "org:", "repo:a/b c", None):
            self.assertFalse(github_runner.target_ok(target), target)
            with self.assertRaises(ValueError):
                github_runner.runner_url(target)
        self.assertTrue(github_runner.target_ok("org:example-org"))

    def test_only_the_roles_own_units_strictly(self):
        """The role's units for this instance's runners; any other actions.runner.* unit (svc.sh's, another instance's
        name, a number out of range) is another's, which the role refuses and the read reports."""
        lines = UNITS + ["actions.runner.example-org-web-app.runner.service enabled enabled", "actions.runner.other-1.service enabled enabled",
                         "actions.runner.runner-0.service enabled enabled", "actions.runner.runner-1.service.d enabled enabled",
                         "actions.runner.runner-21.service enabled enabled", ""]
        found = github_runner.runner_units(lines, "runner")
        self.assertEqual(found["ours"], {"runner-1": "actions.runner.runner-1.service", "runner-2": "actions.runner.runner-2.service",
                                         "runner-10": "actions.runner.runner-10.service"})
        self.assertEqual(list(found["ours"]), ["runner-1", "runner-2", "runner-10"])
        self.assertEqual(found["others"], ["actions.runner.example-org-web-app.runner.service", "actions.runner.other-1.service",
                                           "actions.runner.runner-0.service", "actions.runner.runner-1.service.d", "actions.runner.runner-21.service"])
        self.assertEqual(github_runner.runner_units(None, "runner"), {"ours": {}, "others": []})

    def test_what_each_runner_needs(self):
        wanted = github_runner.runner_record("org:example-org", ["deploy", "ci"])
        self.assertEqual(wanted, "target: org:example-org\nlabels: deploy,ci\n")
        self.assertEqual(github_runner.runner_action(False, None, wanted), "register")
        self.assertEqual(github_runner.runner_action(False, wanted, wanted), "register") # a job deleted .runner
        self.assertEqual(github_runner.runner_action(True, wanted, wanted), "keep")
        # A new target or labels, or no record of what it was registered with: removed from GitHub first.
        self.assertEqual(github_runner.runner_action(True, github_runner.runner_record("repo:example-org/web-app", ["deploy", "ci"]), wanted), "reregister")
        self.assertEqual(github_runner.runner_action(True, github_runner.runner_record("org:example-org", ["deploy"]), wanted), "reregister")
        self.assertEqual(github_runner.runner_action(True, None, wanted), "reregister")
        with self.assertRaises(ValueError):
            github_runner.runner_record("example-org", ["deploy"])

    def test_a_smaller_count_removes_the_highest_numbered(self):
        installed = ["runner-1", "runner-2", "runner-3", "runner-10", "runner-3"]
        self.assertEqual(github_runner.runners_to_remove(installed, github_runner.runner_names("runner", 2)), ["runner-10", "runner-3"])
        self.assertEqual(github_runner.runners_to_remove(installed[:2], github_runner.runner_names("runner", 4)), [])
        self.assertEqual(github_runner.runners_to_remove(installed, []), ["runner-10", "runner-3", "runner-2", "runner-1"])

    def test_the_filters_are_registered(self):
        self.assertEqual(set(github_runner.FilterModule().filters()), {
            "github_runner_target_ok", "github_runner_url", "github_runner_names", "github_runner_number", "github_runner_unit",
            "github_runner_units", "github_runner_record", "github_runner_action", "github_runner_actions", "github_runner_to_remove"})


class CatalogTest(unittest.TestCase):
    def test_the_entry(self):
        entry = yaml.safe_load((ROLE / "meta/console.yml").read_text())
        self.assertEqual(entry["depends_on"], [])
        self.assertNotIn("with Docker", entry["description"])
        self.assertEqual(entry["removes"], "uninstall")
        self.assertEqual(list(entry["inputs"]), ["target", "runners", "labels", "user"])
        self.assertEqual(entry["inputs"]["runners"]["max"], github_runner.MAX_RUNNERS)
        self.assertIs(entry["inputs"]["user"]["required"], False)
        self.assertIs(entry["inputs"]["user"]["fixed"], True)
        self.assertTrue({"root", "postgres", "cloudflared", "docker"} <= set(entry["inputs"]["user"]["reserved"]))
        self.assertFalse([spec for spec in entry["inputs"].values() if spec["type"] == "secret"]) # no token is an input

    def test_the_inventory_takes_a_runner_alone(self):
        body = "github_runner:\n  target: repo:example-org/web-app\n  runners: 1\n  labels: [ci]\n  user: runner\n"
        header = inventory.FIRST_LINE + "# the console refuses to overwrite a changed file. Change it through the console instead.\n"
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "instance_runner.services.yml"
            path.write_text(f"{header}# checksum: sha256:{hashlib.sha256(body.encode()).hexdigest()}\n\n{body}")
            found, roles = inventory.host_vars(path, inventory.body(path), inventory.catalog())
        self.assertEqual(roles, ["github_runner"])
        self.assertEqual(found["github_runner_target"], "repo:example-org/web-app")

    def test_the_user_is_a_default_the_inventory_beats(self):
        """Role vars beat the inventory, so the user is a default: the services file's User input comes first."""
        self.assertNotIn("github_runner_user", yaml.safe_load((ROLE / "vars/main.yml").read_text()))
        self.assertEqual(yaml.safe_load((ROLE / "defaults/main.yml").read_text())["github_runner_user"], "runner")


class OrderTest(unittest.TestCase):
    """Everything the role refuses, it refuses before it changes anything on the instance."""

    READ_ONLY = {"ansible.builtin.assert", "ansible.builtin.set_fact", "ansible.builtin.command", "ansible.builtin.slurp", "ansible.builtin.getent", "ansible.builtin.fail",
                 "ansible.builtin.find", "ansible.builtin.stat"}

    def test_refusals_come_before_any_change(self):
        plays = yaml.safe_load((ROLE / "tasks/main.yml").read_text())
        names = [task["name"] for task in plays]
        self.assertLess(names.index("Refuse what the role won't change"), names.index("Install the runners"))
        before = [inner for task in plays[:names.index("Install the runners")] for inner in task.get("block", [task])]
        self.assertEqual([task["name"] for task in before if "ansible.builtin.fail" in task], ["Refuse another runner service", "Refuse a user the role didn't create"])
        for task in before:
            modules = set(task) & {key for key in task if key.startswith("ansible.")}
            self.assertTrue(modules <= self.READ_ONLY, task["name"])
            if "ansible.builtin.command" in task:
                self.assertIs(task["changed_when"], False, task["name"])
        install = [inner["name"] for inner in plays[names.index("Install the runners")]["block"]]
        self.assertNotIn("Refuse another runner service", install)

    def test_a_runner_to_register_without_its_token_fails_before_any_change(self):
        """Every runner the run would register (again) needs its token, checked in the read-only block, so a missing one
        fails before anything is stopped or cleared; a runner to re-register says to Check and approve."""
        found = tasks()
        task = found["Refuse a runner to register without its token"]
        names = list(found)
        self.assertLess(names.index("Refuse a runner to register without its token"), names.index("Install the tools jobs use on the host"))
        wanted = github_runner.runner_record("org:example-org", ["deploy"])
        records = [{"item": "runner-1", "content": b64(wanted)}, {"item": "runner-2", "content": b64("target: org:other\nlabels: deploy\n")}, {"item": "runner-3", "failed": False}]
        variables = {**templar(["github_runner"]).available_variables, "github_runner_registered": ["runner-1", "runner-2"],
                     "github_runner_records_read": {"results": records}}
        actions = render(variables, found["Decide what each runner needs"]["ansible.builtin.set_fact"]["github_runner_actions"])
        self.assertEqual(actions, {"runner-1": "keep", "runner-2": "reregister", "runner-3": "register"})
        variables["github_runner_actions"] = actions
        self.assertEqual(render(variables, task["loop"]), ["runner-2", "runner-3"])
        self.assertIn("Check and approve to finish the runner's change.", render({**variables, "item": "runner-2"}, task["ansible.builtin.assert"]["fail_msg"]))
        self.assertIn("isn't registered and has no registration token", render({**variables, "item": "runner-3"}, task["ansible.builtin.assert"]["fail_msg"]))
        self.assertEqual(task["ansible.builtin.assert"]["that"], ["lookup('ansible.builtin.env', 'OP_WORKS_RUNNER_REGISTRATION_TOKEN_' ~ (item | github_runner_number)) | length > 0"])
        # And again for each runner, before its unpack, stop, deregistration or clearing.
        runner = list(tasks("runner.yml"))
        for later in ("Unpack the release for the runner", "Stop the runner after its job", "Deregister the runner", "Clear the runner's old registration"):
            self.assertLess(runner.index("Check the runner's registration token is set"), runner.index(later), later)

    def test_the_admin_user_has_a_default(self):
        task = tasks()["Check the inputs"]
        self.assertIn("github_runner_user != (ansible_user | default('engineer'))", task["ansible.builtin.assert"]["that"])
        base = {"github_runner_user": "engineer", "github_runner_target": "org:example-org", "github_runner_runners": 1, "github_runner_labels": ["deploy"], "role_path": str(ROLE)}
        templating = with_vars(engine(base), task)
        self.assertFalse(templating.evaluate_conditional(trust_as_template("github_runner_user != (ansible_user | default('engineer'))")))


class InputsTest(unittest.TestCase):
    def check(self, **variables):
        task = tasks()["Check the inputs"]
        base = {"github_runner_user": "runner", "github_runner_target": "org:example-org", "github_runner_runners": 3, "github_runner_labels": ["deploy"]}
        templating = with_vars(engine({**base, "ansible_user": "admin", "role_path": str(ROLE), **variables}), task)
        return all(templating.evaluate_conditional(trust_as_template(condition)) for condition in task["ansible.builtin.assert"]["that"])

    def test_inputs_are_checked_again_on_the_instance(self):
        self.assertTrue(self.check())
        self.assertTrue(self.check(github_runner_target="repo:jane-doe/side-project", github_runner_runners=20, github_runner_user="ci"))
        self.assertFalse(self.check(github_runner_target="example-org"))
        self.assertFalse(self.check(github_runner_runners=21))
        self.assertFalse(self.check(github_runner_labels=["Deploy"]))
        for user in ("root", "postgres", "cloudflared", "admin", "Runner"):
            self.assertFalse(self.check(github_runner_user=user), user)

    def test_names_and_record(self):
        variables = templar(["github_runner"]).available_variables
        self.assertEqual(variables["github_runner_names"], ["runner-1", "runner-2", "runner-3"])
        self.assertEqual(variables["github_runner_wanted"], "target: org:example-org\nlabels: deploy\n")


class UserTest(unittest.TestCase):
    """One shared user, created by the role and fixed after install: never an account the role didn't create."""

    def refused(self, created, existing, user="runner"):
        task = tasks()["Refuse a user the role didn't create"]
        content = {"content": b64(f"{created}\n")} if created else {"failed": False, "msg": "file not found"}
        templating = templar(["github_runner"], github_runner_user=user, github_runner_created=content,
                             ansible_facts={"getent_passwd": {user: ["x", "999"]} if existing else {}})
        with_vars(templating, task)
        return runs(task, templating), render(templating.available_variables, task["ansible.builtin.fail"]["msg"]).strip()

    def test_a_new_user_the_role_creates(self):
        self.assertFalse(self.refused(None, existing=False)[0])

    def test_the_user_it_created(self):
        self.assertFalse(self.refused("runner", existing=True)[0])

    def test_an_account_it_didnt_create(self):
        refused, message = self.refused(None, existing=True)
        self.assertTrue(refused)
        self.assertEqual(message, "runner is an account on this instance that the role did not create: choose another user.")

    def test_fixed_after_install(self):
        refused, message = self.refused("runner", existing=False, user="ci")
        self.assertTrue(refused)
        self.assertEqual(message, "The runners run as runner, fixed at install: to use ci, Remove the runner and install it again.")

    def test_the_record_is_roots(self):
        task = tasks()["Record the user the role created"]["ansible.builtin.copy"]
        self.assertEqual((task["dest"], task["owner"], task["mode"]), ("{{ github_runner_records }}/user", "root", "0644"))
        self.assertEqual(yaml.safe_load((ROLE / "vars/main.yml").read_text())["github_runner_records"], "/usr/local/lib/op-works/github-runner")


class DockerTest(unittest.TestCase):
    """RUNNER-DOCKER-OPTIONAL for the shared user: the docker group and the Docker clean-up only with docker."""

    def test_docker_is_the_instances_docker_service(self):
        self.assertIs(templar(["github_runner"]).available_variables["github_runner_docker"], False)
        self.assertIs(templar(["docker", "github_runner"]).available_variables["github_runner_docker"], True)
        other = templar(["github_runner"], groups={"docker": ["web.example.net"], "github_runner": [HOST]})
        self.assertIs(other.available_variables["github_runner_docker"], False)

    def test_a_runner_alone_has_no_docker_group_and_no_docker_clean_up(self):
        templating = templar(["github_runner"])
        found = tasks()
        user = found["Create the runners' user"]["ansible.builtin.user"]
        self.assertEqual(render(templating.available_variables, user["groups"]), [])
        self.assertIs(user["append"], False) # the whole list: a user that was in the docker group leaves it
        for name in DOCKER_ONLY:
            self.assertFalse(runs(found[name], templating), name)
        for name in WITHOUT_DOCKER_ONLY:
            self.assertTrue(runs(found[name], templating), name)
        self.assertEqual(found["Remove the Docker clean-up"]["loop"], DOCKER_CLEANUP)
        self.assertEqual(found["Remove the Docker clean-up"]["notify"], "Reload systemd")
        for name in ("Install the job-completed clean-up", "Make the clean-up's lock file"):
            self.assertTrue(runs(found[name], templating), name)

    def test_a_runner_with_docker_joins_the_group_and_gets_the_docker_clean_up(self):
        templating = templar(["docker", "github_runner"])
        found = tasks()
        self.assertEqual(render(templating.available_variables, found["Create the runners' user"]["ansible.builtin.user"]["groups"]), ["docker"])
        for name in DOCKER_ONLY:
            self.assertTrue(runs(found[name], templating), name)
        for name in WITHOUT_DOCKER_ONLY:
            self.assertFalse(runs(found[name], templating), name)

    def test_no_timer_to_stop_on_a_runner_that_never_had_docker(self):
        templating = templar(["github_runner"], github_runner_cleanup_timer={"stat": {"exists": False}})
        self.assertFalse(runs(tasks()["Stop the Docker clean-up's timer"], templating))

    def test_the_groups_marker_is_roots_and_touched_on_a_group_change(self):
        task = tasks()["Note when the runners' user's groups changed"]
        self.assertEqual(task["ansible.builtin.file"], {"path": "/usr/local/lib/op-works/runner-groups-changed", "state": "touch", "owner": "root", "group": "root",
                                                        "mode": "0644"})
        self.assertEqual(task["when"], "github_runner_account is changed")
        self.assertEqual(tasks()["Read when the hook and the groups changed"]["loop"], ["runner-hook-changed", "runner-groups-changed"])


class RunnerTest(unittest.TestCase):
    """tasks/runner.yml: each runner registered, kept or re-registered after its job, as root never running a job's file."""

    def runner(self, action, check=False, ours=True, **extra):
        variables = {**templar(["github_runner"]).available_variables, "github_runner_name": "runner-2", "github_runner_action": action,
                     "ansible_check_mode": check, "github_runner_found": {"ours": {"runner-2": "actions.runner.runner-2.service"} if ours else {}, "others": []},
                     # What earlier tasks registered: nothing changed, no marker, the service started.
                     "github_runner_account": {"changed": False}, "github_runner_hook": {"changed": False}, "github_runner_unit_file": {"changed": False},
                     "github_runner_markers": {"results": []}, "github_runner_started_at": {"stdout": "@1"}, "github_runner_stop": {"skipped": True},
                     "github_runner_restart": {"skipped": True}, **extra}
        facts = tasks("runner.yml")["Note the runner's paths"]["ansible.builtin.set_fact"]
        for name, value in facts.items():
            variables[name] = render(variables, value)
        return engine(variables)

    def ran(self, action, **kwargs):
        return {name for name, task in tasks("runner.yml").items() if runs(task, with_vars(self.runner(action, **kwargs), task))}

    def test_paths_and_unit(self):
        variables = self.runner("keep").available_variables
        self.assertEqual((variables["github_runner_folder"], variables["github_runner_service"], variables["github_runner_number"]),
                         ("/opt/actions-runner/runner-2", "actions.runner.runner-2.service", 2))

    def test_what_root_compares_is_its_own_record(self):
        task = tasks("runner.yml")["Decide what the runner needs"]["ansible.builtin.set_fact"]["github_runner_action"]
        base = {**templar(["github_runner"]).available_variables, "github_runner_name": "runner-2"}
        record = {"content": b64("target: org:example-org\nlabels: deploy\n")}
        self.assertEqual(render({**base, "github_runner_registered": ["runner-2"], "github_runner_record": record}, task).strip(), "keep")
        self.assertEqual(render({**base, "github_runner_registered": ["runner-2"], "github_runner_record": {"msg": "not found"}}, task).strip(), "reregister")
        self.assertEqual(render({**base, "github_runner_registered": [], "github_runner_record": record}, task).strip(), "register")
        changed = {"content": b64("target: repo:example-org/web-app\nlabels: deploy\n")}
        self.assertEqual(render({**base, "github_runner_registered": ["runner-2"], "github_runner_record": changed}, task).strip(), "reregister")
        self.assertEqual(tasks("runner.yml")["Read what the runner was registered with"]["ansible.builtin.slurp"]["src"],
                         "{{ github_runner_records }}/{{ github_runner_name }}.registered")

    def test_a_kept_runner_is_left_alone(self):
        ran = self.ran("keep")
        for name in ("Unpack the release for the runner", "Stop the runner after its job", "Deregister the runner", "Register the runner",
                     "Check the runner's registration token is set", "Clear the runner's old registration"):
            self.assertNotIn(name, ran)

    def test_a_new_runner_is_unpacked_and_registered(self):
        ran = self.ran("register", ours=False)
        self.assertTrue({"Unpack the release for the runner", "Check the runner's registration token is set", "Register the runner"} <= ran)
        self.assertFalse({"Stop the runner after its job", "Deregister the runner"} & ran)

    def test_a_new_target_or_labels_waits_for_the_job_then_registers_again(self):
        os.environ["OP_WORKS_RUNNER_REMOVAL_TOKEN_2"] = "AREMOVAL"
        self.addCleanup(os.environ.pop, "OP_WORKS_RUNNER_REMOVAL_TOKEN_2", None)
        ran = self.ran("reregister")
        self.assertTrue({"Stop the runner after its job", "Deregister the runner", "Clear the runner's old registration", "Register the runner"} <= ran)
        self.assertNotIn("Unpack the release for the runner", ran)
        stop = tasks("runner.yml")["Stop the runner after its job"]
        self.assertEqual(stop["ansible.builtin.script"]["cmd"], "runner_job.sh {{ github_runner_service | quote }} {{ github_runner_user | quote }} stop")
        self.assertEqual((stop["retries"] * stop["delay"], stop["until"], stop["failed_when"]), (1800, "github_runner_stop.rc != 3", "github_runner_stop.rc not in [0, 3]"))
        busy = tasks("runner.yml")["Leave the runner unchanged while it runs a job"]
        self.assertTrue(runs(busy, self.runner("reregister", github_runner_stop={"rc": 3})))
        self.assertFalse(runs(busy, self.runner("reregister", github_runner_stop={"skipped": True})))

    def test_check_mode_changes_nothing(self):
        ran = self.ran("reregister", check=True)
        self.assertFalse({"Unpack the release for the runner", "Stop the runner after its job", "Deregister the runner", "Register the runner",
                          "Check the runner's registration token is set", "Clear the runner's old registration"} & ran)

    def test_checking_a_new_host_needs_nothing_an_apply_makes_first(self):
        """A runner added to an instance that never had one is checked before it is applied: no folder of root's to download
        into, no runners' user to become, no clean-up timer to restart."""
        gone = {"stat": {"exists": False}}
        release = tasks()["Download the release"]
        new = {"github_runner_registered": [], "github_runner_names": ["runner-2"]}
        self.assertFalse(runs(release, self.runner("register", check=True, github_runner_records_folder=gone, **new)))
        self.assertTrue(runs(release, self.runner("register", check=True, **new)))  # a second runner's: GitHub is asked
        self.assertTrue(runs(release, self.runner("register", github_runner_records_folder=gone, **new)))
        self.assertFalse(runs(release, self.runner("keep", github_runner_registered=["runner-2"], github_runner_names=["runner-2"])))
        ran = self.ran("register", check=True, ours=False)
        become = {name for name, task in tasks("runner.yml").items() if task.get("become_user")}
        self.assertFalse((become | {"Start the runner"}) & ran)
        self.assertIn("Report the runner would be registered", ran)
        self.assertNotIn("Report the runner would be registered", self.ran("register", ours=False) | self.ran("keep", check=True))
        for name in ("Run the clean-up after every job", "Start the runner"):
            self.assertIn(name, self.ran("register", ours=False) & self.ran("keep", check=True))
        handlers = {handler["name"]: handler for handler in yaml.safe_load((ROLE / "handlers/main.yml").read_text())}
        timer = tasks()["Start the daily clean-up's timer"]
        for task in (handlers["Restart the clean-up timer"], timer):
            self.assertFalse(runs(task, self.runner("register", check=True, github_runner_docker=True, github_runner_cleanup_timer=gone)))
            self.assertTrue(runs(task, self.runner("register", github_runner_docker=True, github_runner_cleanup_timer=gone)))
            self.assertTrue(runs(task, self.runner("keep", check=True, github_runner_docker=True)))  # drift shows
        for task in [*tasks().values(), *tasks("runner.yml").values()]:
            self.assertNotIn("ignore_errors", task)  # a real failure fails the check

    def test_the_docker_group_is_left_out_only_of_a_check_before_it_is_there(self):
        later = yaml.safe_load((ROLE / "vars/main.yml").read_text())["github_runner_group_later"]
        for check, found, expected in ((True, {"docker": None}, True), (True, {"docker": ["x", "999", ""]}, False), (False, {"docker": None}, False), (True, {}, True)):
            self.assertIs(render({"ansible_check_mode": check, "ansible_facts": {"getent_group": found}}, later), expected)
        groups = tasks()["Create the runners' user"]["ansible.builtin.user"]["groups"]
        found = templar(["docker", "github_runner"]).available_variables
        self.assertEqual([render({**found, "github_runner_group_later": later}, groups) for later in (True, False)], [[], ["docker"]])

    def test_tokens_only_on_stdin_and_never_logged(self):
        """The play's environment goes into the remote command line, which ps shows: tokens go in on stdin, read into
        config.sh's own environment by the shell that runs it."""
        found = {**{f"remove {name}": task for name, task in tasks("remove_runner.yml").items()}, **tasks("runner.yml")}
        for name, kind in (("Register the runner", "REGISTRATION"), ("Deregister the runner", "REMOVAL"), ("remove Deregister the runner", "REMOVAL")):
            task = found[name]
            self.assertIs(task["no_log"], True)
            self.assertEqual(task["become_user"], "{{ github_runner_user }}")
            self.assertNotIn("environment", task)
            command = task["ansible.builtin.command"]
            self.assertEqual(command["stdin"], f"{{{{ lookup('ansible.builtin.env', 'OP_WORKS_RUNNER_{kind}_TOKEN_' ~ github_runner_number) }}}}")
            self.assertEqual(command["argv"][:4], ["sh", "-c", 'IFS= read -r ACTIONS_RUNNER_INPUT_TOKEN; export ACTIONS_RUNNER_INPUT_TOKEN; exec ./config.sh "$@"', "sh"])
        argv = found["Register the runner"]["ansible.builtin.command"]["argv"]
        variables = self.runner("register").available_variables
        self.assertEqual([render(variables, arg) for arg in argv[4:]],
                         ["--unattended", "--url", "https://github.com/example-org", "--name", "runner-2", "--labels", "deploy", "--work", "_work", "--replace"])

    def test_no_task_passes_a_token_in_its_environment_or_command_line(self):
        def walk(items):
            for item in items or []:
                yield item
                for key in ("block", "rescue", "always", "tasks"):
                    yield from walk(item.get(key))
        files = [*(ROLE / "tasks").glob("*.yml"), *(ROOT / name for name in ("runner_read.yml", "runner_restart.yml", "github_runner_remove.yml", "playbook.yml"))]
        for path in files:
            for task in walk(yaml.safe_load(path.read_text())):
                self.assertNotIn("TOKEN", yaml.safe_dump(task.get("environment", {})), f"{path.name}: {task.get('name')}")
                for module in ("ansible.builtin.command", "ansible.builtin.shell", "ansible.builtin.script"):
                    args = task.get(module)
                    shown = yaml.safe_dump({k: v for k, v in args.items() if k != "stdin"} if isinstance(args, dict) else args)
                    self.assertNotIn("_TOKEN_", shown, f"{path.name}: {task.get('name')}")

    def test_deregistration_is_unattended_bounded_and_skipped_without_a_token(self):
        for file in ("runner.yml", "remove_runner.yml"):
            task = tasks(file)["Deregister the runner"]
            self.assertEqual(task["ansible.builtin.command"]["argv"][-2:], ["remove", "--unattended"], file)
            self.assertEqual(task["timeout"], 120, file)
            self.assertIn("lookup('ansible.builtin.env', 'OP_WORKS_RUNNER_REMOVAL_TOKEN_' ~ github_runner_number) | length > 0", task["when"], file)
        task = tasks("runner.yml")["Deregister the runner"]
        os.environ.pop("OP_WORKS_RUNNER_REMOVAL_TOKEN_2", None)
        self.assertFalse(runs(task, self.runner("reregister")))
        os.environ["OP_WORKS_RUNNER_REMOVAL_TOKEN_2"] = "AREMOVAL"
        try:
            self.assertTrue(runs(task, self.runner("reregister")))
        finally:
            del os.environ["OP_WORKS_RUNNER_REMOVAL_TOKEN_2"]

    def test_root_writes_nothing_inside_a_runners_folder(self):
        found = tasks("runner.yml")
        unpack = found["Unpack the release for the runner"]
        self.assertEqual(unpack["become_user"], "{{ github_runner_user }}")
        self.assertNotIn("owner", unpack["ansible.builtin.unarchive"])
        self.assertEqual(found["Clear the runner's old registration"]["become_user"], "{{ github_runner_user }}")
        self.assertEqual(found["Run the clean-up after every job"]["become_user"], "{{ github_runner_user }}")
        empty = tasks("remove_runner.yml")["Empty the runner's folder"]
        self.assertEqual((empty["become_user"], empty["ansible.builtin.command"]["argv"]),
                         ("{{ github_runner_user }}", ["find", "{{ github_runner_folder }}", "-mindepth", "1", "-delete"]))

    def test_root_runs_nothing_from_a_runners_folder(self):
        """Root's own unit, whose program runs as the runners' user; installdependencies.sh from root's own copy; the
        record and the release in root's folder. svc.sh isn't used."""
        unit = tasks("runner.yml")["Write the runner's unit"]["ansible.builtin.copy"]
        content = render(self.runner("keep").available_variables, unit["content"])
        self.assertIn("ExecStart=/opt/actions-runner/runner-2/bin/runsvc.sh\nUser=runner\n", content)
        self.assertEqual((unit["owner"], unit["mode"], unit["dest"]), ("root", "0644", "/etc/systemd/system/{{ github_runner_service }}"))
        main = tasks()
        self.assertEqual(main["Install the runners' dependencies"]["ansible.builtin.command"], "{{ github_runner_records }}/release/bin/installdependencies.sh")
        self.assertEqual(main["Unpack root's copy of the release"]["ansible.builtin.unarchive"]["owner"], "root")
        self.assertEqual(main["Download the release"]["ansible.builtin.get_url"]["dest"], "{{ github_runner_records }}/actions-runner-{{ github_runner_version }}.tar.gz")
        self.assertIs(main["Look for each runner's registration"]["ansible.builtin.stat"]["follow"], False)
        everything = "".join((ROLE / "tasks" / name).read_text() for name in ("main.yml", "runner.yml", "remove_runner.yml", "uninstall.yml"))
        self.assertNotIn("svc.sh install", everything)
        self.assertNotIn("./svc.sh", everything)

    def test_another_runner_service_is_refused(self):
        task = tasks()["Refuse another runner service"]
        self.assertTrue(runs(task, templar(["github_runner"], github_runner_found=github_runner.runner_units(UNITS + ["actions.runner.example-org.lb.service x"], "runner"))))
        self.assertFalse(runs(task, templar(["github_runner"], github_runner_found=github_runner.runner_units(UNITS, "runner"))))

    def test_the_count_and_removal_loops(self):
        main = tasks()
        variables = {**templar(["github_runner"], github_runner_runners=2).available_variables,
                     "github_runner_found": github_runner.runner_units(UNITS, "runner"),
                     "github_runner_record_files": {"files": [{"path": "/usr/local/lib/op-works/github-runner/runner-3.registered"}]}}
        self.assertEqual(render(variables, main["Remove the runners the count no longer has"]["loop"]), ["runner-10", "runner-3"])
        self.assertEqual(main["Install each runner"]["loop"], "{{ github_runner_names }}")
        registered = {**variables, "github_runner_registrations": {"results": [
            {"item": "runner-1", "stat": {"exists": True, "isreg": True}}, {"item": "runner-2", "stat": {"exists": True, "isreg": False}}]}}
        self.assertEqual(render(registered, main["Note which runners are registered"]["ansible.builtin.set_fact"]["github_runner_registered"]), ["runner-1"])

    def restart_runs(self, groups=False, hook=False, unit=False, action="keep", hook_marker=None, groups_marker=None, since=1_796_810_400):
        task = tasks("runner.yml")["Restart the runner for its new hook, unit or groups"]
        markers = [{"stat": {"exists": True, "mtime": float(mtime)}} if mtime else {"stat": {"exists": False}} for mtime in (hook_marker, groups_marker)]
        started = {"stdout": f"@{since}"} if since is not None else {"stdout": ""}
        templating = self.runner(action, github_runner_account={"changed": groups}, github_runner_hook={"changed": hook},
                                 github_runner_unit_file={"changed": unit}, github_runner_markers={"results": markers}, github_runner_started_at=started)
        return runs(task, with_vars(templating, task))

    def test_a_change_restarts_a_kept_runner_after_its_job(self):
        """The listener and its jobs keep the groups, hook and unit they started with: a change restarts the runner
        (after its job), so jobs lose the docker group with docker, or gain it."""
        self.assertTrue(self.restart_runs(groups=True))
        self.assertTrue(self.restart_runs(hook=True))
        self.assertTrue(self.restart_runs(unit=True))
        self.assertFalse(self.restart_runs())
        self.assertFalse(self.restart_runs(groups=True, action="register")) # a new runner starts with its groups
        self.assertFalse(self.restart_runs(groups=True, action="reregister")) # stopped and started again
        task = tasks("runner.yml")["Restart the runner for its new hook, unit or groups"]
        self.assertEqual(task["ansible.builtin.script"]["cmd"], "runner_job.sh {{ github_runner_service | quote }} {{ github_runner_user | quote }} restart")

    def test_a_restart_a_job_held_up_is_made_by_the_next_run(self):
        started = 1_796_810_400
        self.assertTrue(self.restart_runs(groups_marker=started + 600, since=started))
        self.assertTrue(self.restart_runs(hook_marker=started + 600, since=started))
        self.assertFalse(self.restart_runs(groups_marker=started + 600, hook_marker=started - 60, since=started + 900))
        self.assertFalse(self.restart_runs(groups_marker=started + 600, since=None))
        busy = tasks("runner.yml")["Say the runner still has its old hook, unit or groups"]
        self.assertIn("The role's next run restarts it", busy["ansible.builtin.debug"]["msg"])
        self.assertEqual(busy["when"], "(github_runner_restart.rc | default(0)) == 3")


class RemoveTest(unittest.TestCase):
    """A smaller count and Remove: each runner after its job, deregistered with a removal token, then its files gone."""

    def test_remove_one_runner(self):
        found = tasks("remove_runner.yml")
        stop = found["Stop the runner after its job"]
        self.assertEqual((stop["retries"] * stop["delay"], stop["failed_when"]), (1800, "github_runner_stop.rc not in [0, 3]"))
        deregister = found["Deregister the runner"]
        self.assertIs(deregister["no_log"], True)
        self.assertIs(deregister["failed_when"], False) # the worker deletes what's left in GitHub
        self.assertEqual(deregister["ansible.builtin.command"]["stdin"], "{{ lookup('ansible.builtin.env', 'OP_WORKS_RUNNER_REMOVAL_TOKEN_' ~ github_runner_number) }}")
        self.assertEqual(found["Remove the runner's unit, folder and record"]["loop"],
                         ["/etc/systemd/system/{{ github_runner_service }}", "{{ github_runner_folder }}", "{{ github_runner_records }}/{{ github_runner_name }}.registered"])
        self.assertEqual(found["Leave the runner while it runs a job"]["when"], "(github_runner_stop.rc | default(0)) == 3")

    def test_uninstall_finds_what_is_installed_from_systemd_and_roots_records(self):
        found = tasks("uninstall.yml")
        variables = {"github_runner_found": github_runner.runner_units(UNITS, "runner"),
                     "github_runner_record_files": {"files": [{"path": "/usr/local/lib/op-works/github-runner/runner-3.registered"}]}}
        self.assertEqual(render(variables, found["Remove each runner"]["loop"]), ["runner-10", "runner-3", "runner-2", "runner-1"])
        self.assertEqual(found["Read which user the role created"]["ansible.builtin.slurp"]["src"], "{{ github_runner_records }}/user")
        self.assertEqual(found["Remove the runners' user"]["when"], "github_runner_user | length > 0")
        names = list(found)
        kill = found["Stop the runners' user's leftover processes"]
        self.assertLess(names.index("Check the recorded user"), names.index("Stop the runners' user's leftover processes"))
        check = found["Check the recorded user"]
        for user, ok in (("runner", True), ("root", False), ("postgres", False), ("engineer", False), ("Bad User", False)):
            templating = with_vars(engine({"github_runner_user": user, "role_path": str(ROLE)}), check)
            self.assertIs(all(templating.evaluate_conditional(trust_as_template(c)) for c in check["ansible.builtin.assert"]["that"]), ok, user)
        self.assertLess(names.index("Stop the runners' user's leftover processes"), names.index("Remove the runners' user"))
        self.assertEqual(kill["ansible.builtin.command"]["argv"], ["pkill", "-KILL", "-u", "{{ github_runner_user }}"])
        self.assertEqual(kill["failed_when"], "github_runner_killed.rc not in [0, 1]") # 1: nothing left to kill
        self.assertEqual(found["Note the runners' user"]["ansible.builtin.set_fact"]["github_runner_user"],
                         "{{ (github_runner_created.content | default('') | b64decode).strip() }}") # the name the role recorded
        play = yaml.safe_load((ROOT / "github_runner_remove.yml").read_text())[0]
        self.assertEqual(play["hosts"], "all")
        # The instance is reached before any task runs, in every removal: the console reads "nothing ran" from the recap.
        for name in ("github_runner_remove.yml", "cloudflare_tunnel_remove.yml", "fleet_agent_remove.yml"):
            removal = yaml.safe_load((ROOT / name).read_text())[0]
            self.assertIs(removal.get("gather_facts", True), True, name)
            self.assertEqual(removal["gather_subset"], ["min"], name)
        self.assertEqual(play["tasks"][0]["ansible.builtin.assert"]["that"], ["ansible_limit is defined", "ansible_play_hosts_all | length == 1"])
        self.assertEqual(play["tasks"][1]["ansible.builtin.include_role"], {"name": "github_runner", "tasks_from": "uninstall"})

    def test_the_handlers_reload_systemd(self):
        handlers = {handler["name"]: handler for handler in yaml.safe_load((ROLE / "handlers/main.yml").read_text())}
        self.assertIs(handlers["Reload systemd"]["ansible.builtin.systemd_service"]["daemon_reload"], True)


class PlaysTest(unittest.TestCase):
    """runner_read.yml and runner_restart.yml cover every runner of the install."""

    def test_the_read_reports_each_runner(self):
        read = play_tasks("runner_read.yml")
        found = github_runner.runner_units(UNITS[:2] + ["actions.runner.example-org.lb.service x"], "runner")
        variables = {"runner_found": found, "github_runner_home": "/opt/actions-runner",
                     "runner_unit": {"results": [{"stdout": "ActiveState=active\nMainPID=10"}, {"stdout": "ActiveState=inactive\nMainPID=0"}]},
                     "runner_registration": {"results": [{"stat": {"exists": True, "isreg": True}}, {"stat": {"exists": True, "isreg": False}}]},
                     "runner_worker": {"results": [{"rc": 0, "stdout": "185\n"}, {"rc": 1, "stdout": ""}]},
                     "runner_journal": {"results": [{"stdout_lines": ["2026-12-16 14:00:02Z: Running job: deploy", "noise"]}, {"skipped": True}]}}
        self.assertEqual(render(variables, read["Measure the work folders"]["ansible.builtin.command"]["argv"]),
                         ["du", "-sbc", "--one-file-system", "/opt/actions-runner/runner-1/_work", "/opt/actions-runner/runner-2/_work"])
        gather = read["Gather each runner"]
        report = []
        for index, name in enumerate(found["ours"]):
            local = {**variables, "item": name, "runner_index": index, "runner_report": report}
            local.update({key: trust_as_template(value) for key, value in gather["vars"].items()})
            report = render(local, gather["ansible.builtin.set_fact"]["runner_report"])
        self.assertEqual(report, [
            {"name": "runner-1", "service": "actions.runner.runner-1.service", "unit": "ActiveState=active\nMainPID=10", "registered": True,
             "worker_seconds": 185, "job_lines": ["2026-12-16 14:00:02Z: Running job: deploy"]},
            {"name": "runner-2", "service": "actions.runner.runner-2.service", "unit": "ActiveState=inactive\nMainPID=0", "registered": False,
             "worker_seconds": None, "job_lines": []}])
        total = read["Report the runners"]["vars"]["runner_work_total"]
        self.assertEqual(render({"runner_work": {"stdout_lines": ["10\t/a", "20\t/b", "30\ttotal"]}}, total).strip(), "30")
        self.assertEqual(render({"runner_work": {"skipped": True}}, total).strip(), "")

    def test_the_restart_reports_each_runner(self):
        restart = play_tasks("runner_restart.yml")
        task = restart["Report the restart"]
        variables = {"runner_found": github_runner.runner_units(UNITS[:2], "runner"), "runner_since": {"stdout": "100"},
                     "runner_active": {"results": [{"stdout": "ActiveState=active\nActiveEnterTimestamp=@200"}, {"stdout": "ActiveState=active\nActiveEnterTimestamp=@50"}]}}
        variables.update({key: trust_as_template(value) for key, value in task["vars"].items()})
        self.assertEqual(render(variables, task["ansible.builtin.debug"]["msg"]),
                         'OP_WORKS_RUNNER_RESTART {"restarted": ["runner-1"], "busy": ["runner-2"], "active": {"runner-1": "active", "runner-2": "active"}}')
        each = restart["Restart each runner after its job"]
        self.assertEqual(render({**variables, "runner_user": "runner"}, each["ansible.builtin.script"]["cmd"]).split(),
                         ["roles/github_runner/files/runner_job.sh", "--each", "runner", "100", "actions.runner.runner-1.service", "actions.runner.runner-2.service"])
        self.assertEqual((each["retries"] * each["delay"], each["until"]), (1800, "runner_restart.rc != 3"))


class StandIns:
    """A folder with stand-ins for systemctl, pgrep and ps, whose answers are files: state/<unit>.pid (main pid),
    state/<unit>.start (ActiveEnterTimestamp), state/<pid>.children (pgrep -P), and calls (what was run)."""

    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.bin = self.dir / "bin"
        self.state = self.dir / "state"
        self.bin.mkdir()
        self.state.mkdir()
        self.calls = self.dir / "calls"
        self.executable(self.bin / "systemctl", f"""#!/bin/sh
state={self.state}
case "$1" in
  show)
    for unit; do :; done
    case "$*" in
      *MainPID*) cat "$state/$unit.pid" 2>/dev/null || echo 0 ;;
      *ActiveEnterTimestamp*) cat "$state/$unit.start" 2>/dev/null || echo ;;
    esac ;;
  *) echo "$*" >> {self.calls} ;;
esac
""")
        self.executable(self.bin / "pgrep", f"""#!/bin/sh
parent=""; pattern=""
while [ $# -gt 0 ]; do
  case "$1" in -P) parent=$2; shift ;; -f) pattern=$2; shift ;; -u) shift ;; esac
  shift
done
file={self.state}/$parent.children
[ -f "$file" ] || exit 1
case "$pattern" in
  *Listener*) grep Listener "$file" | cut -d' ' -f1 ;;
  *Worker*) grep Worker "$file" | cut -d' ' -f1 ;;
  *) cut -d' ' -f1 "$file" ;;
esac | grep . || exit 1
""")
        self.executable(self.bin / "ps", "#!/bin/sh\necho ' 185'\n")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def executable(self, path, text):
        path.write_text(text)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)

    def runner(self, unit, main, busy=False, start=50):
        (self.state / f"{unit}.pid").write_text(f"{main}\n")
        (self.state / f"{unit}.start").write_text(f"@{start}\n")
        (self.state / f"{main}.children").write_text(f"{main + 1} node\n")
        (self.state / f"{main + 1}.children").write_text(f"{main + 2} Runner.Listener\n")
        if busy:
            (self.state / f"{main + 2}.children").write_text(f"{main + 3} Runner.Worker\n")

    def run_script(self, *args):
        env = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}"}
        result = subprocess.run(["sh", str(ROLE / "files/runner_job.sh"), *args], env=env, capture_output=True, text=True, check=False)
        calls = self.calls.read_text().splitlines() if self.calls.exists() else []
        return result.returncode, result.stdout.strip(), calls


class RunnerJobTest(StandIns, unittest.TestCase):
    def test_a_busy_runners_job_and_its_age(self):
        self.runner("a.service", 100, busy=True)
        self.assertEqual(self.run_script("a.service", "runner"), (0, "185", []))
        self.assertEqual(self.run_script("a.service", "runner", "stop"), (3, "", []))
        self.assertEqual(self.run_script("a.service", "runner", "restart"), (3, "", []))

    def test_an_idle_runner_is_stopped_or_restarted(self):
        self.runner("a.service", 100)
        self.assertEqual(self.run_script("a.service", "runner")[0], 1)
        self.assertEqual(self.run_script("a.service", "runner", "stop"), (0, "", ["stop -- a.service"]))
        self.assertEqual(self.run_script("a.service", "runner", "restart")[2], ["stop -- a.service", "restart -- a.service"])

    def test_each_runner_restarts_after_its_own_job(self):
        """--each restarts the idle runners and names the busy ones; one restarted since isn't restarted again."""
        self.runner("a.service", 100)
        self.runner("b.service", 200, busy=True)
        self.runner("c.service", 300, start=150)
        self.assertEqual(self.run_script("--each", "runner", "100", "a.service", "b.service", "c.service"), (3, "busy: b.service", ["restart -- a.service"]))
        (self.state / "a.service.start").write_text("@120\n") # the restart above
        (self.state / "202.children").unlink() # b's job ended
        self.assertEqual(self.run_script("--each", "runner", "100", "a.service", "b.service", "c.service"), (0, "", ["restart -- a.service", "restart -- b.service"]))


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

    def test_the_docker_clean_up_only_from_roots_folder(self):
        """The hook names the Docker clean-up by its absolute path in root's folder, never one in a runner's folder; the
        daily run skips while any runner's job runs."""
        hook = (ROLE / "files/runner-job-completed.sh").read_text()
        self.assertIn("[ -x /usr/local/lib/op-works/runner-docker-cleanup.sh ]", hook)
        self.assertIn("pgrep -f 'bin/Runner.Worker'", hook)
        commands = [line for line in hook.splitlines() if not line.lstrip().startswith("#")]
        self.assertFalse([line for line in commands if line.lstrip().startswith("docker ")])


if __name__ == "__main__":
    unittest.main()
