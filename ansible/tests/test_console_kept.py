"""On the instance that runs the console, the worker never runs the docker and postgres roles (Runs::AnsibleWork#playbook
skips their tags), since they can restart Docker or recreate PostgreSQL, which the worker itself is using. That holds only
while nothing else there does either: this finds every task, in any other role or play, that could. One that is new fails
here until someone has said why it can't, or has kept it off the console's own instance."""
import re
import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.plugins.loader import init_plugin_loader
from ansible.template import Templar, trust_as_template

init_plugin_loader()

ROOT = Path(__file__).resolve().parent.parent
KEPT = ("docker", "postgres")
# What may stay, and why the console's PostgreSQL and Docker keep running.
KNOWN = {
    ("backup_agent", "Redeploy postgres without pgBackRest (a restart of a few seconds)"): "stopped first by backup_agent_keep_postgres",
    ("backup_agent", "Redeploy postgres with pgBackRest (a restart of a few seconds)"): "stopped first by backup_agent_keep_postgres",
    ("plausible", "Stack deploy"): "a Compose project of its own",
}
READS = re.compile(r"^community\.docker\.(\w+_info|docker_container_exec|docker_image_build|docker_image_pull)$")
SERVICES = ("service", "systemd", "systemd_service")
COMMANDS = ("command", "shell", "raw", "script")
TOUCHES = re.compile(r"\bdocker(\s+|-)(compose|restart|stop|kill|rm|down|update|system|container|network)\b|\b(systemctl|service)\b.*\b(docker|containerd)\b|\b(reboot|shutdown|poweroff)\b|\bdpkg\b|\bapt(-get)?\b.*\b(upgrade|docker|containerd)", re.S)


def tasks(items):
    for item in items or []:
        yield item
        for part in ("block", "rescue", "always"):
            yield from tasks(item.get(part))


def risky(task):
    """Why a task could stop Docker or PostgreSQL, or None."""
    for key, given in task.items():
        module = key.removeprefix("ansible.builtin.").removeprefix("ansible.legacy.")
        text = str(given)
        if key.startswith("community.docker.") and not READS.match(key):
            return "changes containers"
        if module in SERVICES and isinstance(given, dict) and re.search(r"docker|containerd", str(given.get("name"))) and given.get("state") not in (None, "started"):
            return "stops a service"
        if module in COMMANDS and TOUCHES.search(" ".join(given.get("argv", [])) + text if isinstance(given, dict) else text):
            return "runs a command on Docker"
        if module in ("apt", "package") and re.search(r"docker|containerd|dist|upgrade", text):
            return "installs or upgrades packages"
        if module in ("include_role", "import_role") and re.search(r"docker|postgres|\{\{", text):
            return "runs a role"
        if module == "reboot":
            return "reboots"
    return None


class ConsoleKeptTest(unittest.TestCase):
    def setUp(self):
        self.plays = yaml.safe_load((ROOT / "playbook.yml").read_text())

    def roles(self):
        return {r["role"]: (play, r) for play in self.plays for r in play.get("roles", [])}

    def test_the_two_roles_are_skipped_by_their_own_tags(self):
        roles = self.roles()
        for role in KEPT:
            self.assertEqual(roles[role][1].get("tags"), role)
            self.assertEqual([r["role"] for r in roles[role][0]["roles"]], [role])

    def test_no_play_does_anything_outside_its_roles(self):
        for play in self.plays:
            self.assertFalse({"pre_tasks", "post_tasks", "handlers"} & set(play), play["name"])
            # Or only checks something (UBI-ROLES).
            self.assertEqual({key for task in play.get("tasks", []) for key in task} - {"name", "ansible.builtin.assert", "vars"}, set(), play["name"])

    def test_nothing_else_restarts_docker_or_postgres(self):
        found = {}
        for role in sorted(set(self.roles()) - set(KEPT)):
            for path in sorted((ROOT / "roles" / role).glob("tasks/*.yml")) + sorted((ROOT / "roles" / role).glob("handlers/*.yml")):
                for task in tasks(yaml.safe_load(path.read_text())):
                    if why := risky(task):
                        found[(role, task.get("name"))] = why
            for meta in (ROOT / "roles" / role).glob("meta/main.yml"):
                self.assertFalse((yaml.safe_load(meta.read_text()) or {}).get("dependencies"), role)
        self.assertEqual(set(found), set(KNOWN), found)

    def test_each_redeploy_is_stopped_first_where_postgres_must_keep_running(self):
        role = ROOT / "roles" / "backup_agent"
        read = lambda name: list(tasks(yaml.safe_load((role / "tasks" / name).read_text())))
        defaults = {k: v for k, v in yaml.safe_load((role / "defaults/main.yml").read_text()).items() if k == "backup_agent_keep_postgres"}

        def stops(the_task, **given):
            self.assertNotIn("when", the_task)
            self.assertFalse({"ignore_errors", "failed_when"} & set(the_task))
            templar = Templar(loader=DataLoader(), variables={**defaults, **given})
            return not all(templar.evaluate_conditional(trust_as_template(c)) for c in the_task["ansible.builtin.assert"]["that"])

        def before(found, name):
            """The one assert on backup_agent_keep_postgres, and that it comes before the task or include called name."""
            guards = [i for i, t in enumerate(found) if "backup_agent_keep_postgres" in str(t.get("ansible.builtin.assert"))]
            self.assertEqual(len(guards), 1, name)
            self.assertLess(guards[0], next(i for i, t in enumerate(found) if t.get("name") == name))
            return found[guards[0]]

        dump = before(read("pg_dump.yml"), "Redeploy postgres without pgBackRest (a restart of a few seconds)")
        rest = before(read("main.yml"), "Back up by pgBackRest")
        self.assertIn("Redeploy postgres with pgBackRest (a restart of a few seconds)", [t.get("name") for t in read("pgbackrest.yml")])
        for keep in (True, False):
            for there in (True, False):
                self.assertEqual(stops(dump, backup_agent_keep_postgres=keep, backup_agent_pgbackrest_compose={"stat": {"exists": there}}), keep and there)
            for method in ("pgbackrest", "pg_dump"):
                self.assertEqual(stops(rest, backup_agent_keep_postgres=keep, backup_agent_method=method), keep and method == "pgbackrest")
        self.assertFalse(stops(dump, backup_agent_pgbackrest_compose={"stat": {"exists": True}}))  # any other instance

    def test_it_would_find_one(self):
        for task in ({"ansible.builtin.command": {"argv": ["docker", "restart", "postgres"]}}, {"ansible.builtin.shell": "systemctl restart docker"}, {"ansible.builtin.service": {"name": "docker", "state": "restarted"}},
                     {"ansible.builtin.apt": {"name": "docker-ce", "state": "latest"}}, {"community.docker.docker_container": {"name": "postgres"}}, {"ansible.builtin.reboot": None}, {"ansible.builtin.include_role": {"name": "docker"}}):
            self.assertIsNotNone(risky(task), task)
        for task in ({"ansible.builtin.command": {"argv": ["docker", "info"]}}, {"ansible.builtin.service": {"name": "cloudflared", "state": "restarted"}}, {"ansible.builtin.apt": {"name": ["age"], "state": "present"}}):
            self.assertIsNone(risky(task), task)


if __name__ == "__main__":
    unittest.main()
