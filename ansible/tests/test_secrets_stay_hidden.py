"""What keeps a secret out of a run's log, held for every task in the playbooks and roles. The log masks each secret the run was
given, and no_log hides a task's result, but not everything: not the message of a module that fails, nor a program's name. So
no_log tasks use only modules whose messages were looked at, and no message, name or argument has a secret in it: one goes in
on stdin, in a container's environment, or as a file's content.

A secret is an environment variable the worker gives a run that NOT_SECRET doesn't name, a service's setting of type secret, what a
no_log task registered (but its exit or HTTP status), and any variable made from one. The value that a role makes on the instance is never returned at all: the last class runs that."""
import os
import re
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
# Each one's messages, when it fails, have no content, stdin or environment that it was given. Look at them before adding one.
MODULES = {"ansible.builtin.assert", "ansible.builtin.command", "ansible.builtin.copy", "ansible.builtin.fetch", "ansible.builtin.script",
           "ansible.builtin.set_fact", "ansible.builtin.slurp", "ansible.builtin.uri", "community.docker.docker_container_exec"}
# What the worker gives a run that is no secret. A new one is held to be a secret until it is named here.
NOT_SECRET = re.compile(r"OP_WORKS_(AGE_RECIPIENT|BACKUP_BUCKET|FLEET_HOST_ID|FLEET_SERVER|PG_[A-Z]+|RESTORE_[A-Z]+|TUNNEL_REPORT)")
# Made from one, but holds nothing of it: the tunnel's ID is in its DNS records, and of a runner's journal and version only what has
# the shape of a job's line or of a version is reported.
NOT_SECRET_VARIABLES = {"cloudflare_tunnel_id", "runner_report", "runner_version_text"}
ENV = re.compile(r"""\b(?:lookup|query|q)\(\s*['"](?:ansible\.builtin\.)?env['"]\s*,\s*['"]([^'"]+)""")
KEYWORDS = {"name", "when", "register", "loop", "loop_control", "become", "become_user", "changed_when", "failed_when", "check_mode", "no_log", "notify", "vars", "until",
            "retries", "delay", "timeout", "tags", "diff", "environment", "ignore_errors", "run_once", "delegate_to", "listen", "async", "poll", "args", "any_errors_fatal"}
BLOCKS = ("block", "rescue", "always")
SAYS = ("ansible.builtin.fail", "ansible.builtin.debug", "fail", "debug")
MESSAGES = ("fail_msg", "success_msg", "msg")


class Loader(yaml.SafeLoader):
    """Ansible's own tags (!unsafe, !vault) read as what they hold."""


Loader.add_multi_constructor("!", lambda loader, _tag, node: loader.construct_scalar(node))


def files():
    return sorted([*(path for path in ROOT.glob("*.yml") if path.name != "requirements.yml"), *ROOT.glob("roles/*/tasks/*.yml"), *ROOT.glob("roles/*/handlers/*.yml")])


def read(path):
    return yaml.load(path.read_text(), Loader)


def tasks(items):
    for item in items or []:
        inner = [key for key in (*BLOCKS, "tasks", "pre_tasks", "post_tasks", "handlers") if isinstance(item.get(key), list)]
        for key in inner:
            yield from tasks(item[key])
        if not inner and "hosts" not in item and "ansible.builtin.import_playbook" not in item:
            yield item


def module(task):
    found = [key for key in task if key not in KEYWORDS and not key.startswith("with_")]
    if len(found) != 1:
        raise AssertionError(f"{task.get('name')}: which of {found} is its module?")
    return found[0]


def strings(value):
    if isinstance(value, dict):
        for key, inner in value.items():
            yield from strings(key)
            yield from strings(inner)
    elif isinstance(value, list):
        for inner in value:
            yield from strings(inner)
    elif isinstance(value, str):
        yield value


def holds(value, secret):
    """The secrets named anywhere in value."""
    found = set()
    for text in strings(value):
        found |= {name for name in ENV.findall(text) if not NOT_SECRET.fullmatch(name)}
        found |= {name for name in secret if re.search(rf"\b{re.escape(name)}\b(?!\.(?:rc|status)\b)", text)}
    return found


def made(node):
    """Every variable set anywhere in node (vars, set_fact), with what it is made from."""
    if isinstance(node, dict):
        for key in ("vars", "ansible.builtin.set_fact", "set_fact"):
            yield from (node[key].items() if isinstance(node.get(key), dict) else ())
        for inner in node.values():
            yield from made(inner)
    elif isinstance(node, list):
        for inner in node:
            yield from made(inner)


def secret_variables(documents, defaults=(), given=()):
    """given, what no_log tasks registered, and every variable made from an environment secret or from one that is."""
    registered = {task["register"] for document in documents for task in tasks(document) if task.get("no_log") and "register" in task}
    secret, pairs = set(given) | registered, [*defaults, *(pair for document in documents for pair in made(document))]
    while more := {name for name, value in pairs if holds(value, secret)} - secret - NOT_SECRET_VARIABLES:
        secret |= more
    return secret


def role_secrets():
    """The secrets of every role: what its settings and defaults say."""
    given, defaults = set(), []
    for path in ROOT.glob("roles/*/meta/console.yml"):
        given |= {f"{path.parts[-3]}_{name}" for name, setting in (read(path).get("inputs") or {}).items() if setting["type"] == "secret"}
    for path in [*ROOT.glob("roles/*/defaults/*.yml"), *ROOT.glob("roles/*/vars/*.yml")]:
        defaults += (read(path) or {}).items()
    return secret_variables([read(path) for path in files()], defaults, given)


def wrong(task, secret):
    """What in the task could put a secret into a log or a list of processes, or [] when nothing could."""
    name, found = module(task), []
    options = task[name] if isinstance(task[name], dict) else {"_raw_params": task[name]}
    options = {**options, **(task.get("args") or {})}
    if task.get("no_log") and name not in MODULES:
        found.append(f"no_log with {name}")
    shown = {"its name": task.get("name"), "its label": (task.get("loop_control") or {}).get("label"), "its environment": task.get("environment")}
    if name in SAYS:
        shown["what it says"] = options
    shown["its message"] = [options.get(key) for key in MESSAGES] if name not in SAYS else None
    shown["its command"] = [options.get(key) for key in ("argv", "cmd", "command", "_raw_params", "free_form")]
    return found + [f"{'no_log or not, ' if task.get('no_log') else ''}{where} has {', '.join(sorted(names))}" for where, value in shown.items() if (names := holds(value, secret))]


class SecretsStayHiddenTest(unittest.TestCase):
    def test_no_task_could_show_one(self):
        secret = role_secrets()
        self.assertEqual([f"{path.relative_to(ROOT)}: {task.get('name')}: {said}" for path in files() for task in tasks(read(path)) for said in wrong(task, secret)], [])

    def test_a_play_gives_none_in_its_environment(self):
        secret = role_secrets()
        plays = [(path, play) for path in files() if path.parent == ROOT for play in read(path) if isinstance(play, dict)]
        self.assertEqual([f"{path.name}: {names}" for path, play in plays if (names := holds(play.get("environment"), secret))], [])

    def test_it_knows_the_secrets_there_are(self):
        self.assertLessEqual({"postgres_app_password", "cloudflare_tunnel_credential", "fleet_agent_token", "postgres_set_password", "tunnel_read_config"}, role_secrets())

    def test_every_module_it_allows_is_in_use(self):
        self.assertEqual({module(task) for path in files() for task in tasks(read(path)) if task.get("no_log")}, MODULES)

    def test_it_finds_each_kind_of_mistake(self):
        env = "{{ lookup('ansible.builtin.env', 'OP_WORKS_NEW_TOKEN_' ~ n) }}"
        for bad in ({"ansible.builtin.shell": "true", "no_log": True},
                    {"ansible.builtin.debug": {"msg": "it is {{ made }}"}},
                    {"ansible.builtin.debug": {"var": "made"}},
                    {"ansible.builtin.debug": {"msg": "it said {{ hidden.stdout }}"}},
                    {"ansible.builtin.fail": {"msg": env}},
                    {"ansible.builtin.assert": {"that": ["true"], "fail_msg": "{{ given }} is wrong"}},
                    {"ansible.builtin.command": {"argv": ["login", "--password", "{{ given | quote }}"]}, "no_log": True},
                    {"ansible.builtin.command": {"argv": ["{{ made }}"]}, "no_log": True},
                    {"ansible.builtin.command": "login {{ given }}"},
                    {"ansible.builtin.shell": {"cmd": "login {{ given }}"}},
                    {"ansible.builtin.command": {"argv": ["login"]}, "environment": {"TOKEN": env}},
                    {"ansible.builtin.copy": {"content": "{{ item }}", "dest": "/x"}, "loop_control": {"label": "{{ given }}"}, "no_log": True}):
            with self.subTest(bad):
                document = [{"hosts": "all", "vars": {"made": "{{ given | b64encode }}"}, "tasks": [{"ansible.builtin.command": "true", "register": "hidden", "no_log": True}, {"block": [{"name": "A task", **bad}]}]}]
                _, task = tasks(document)
                self.assertEqual(len(wrong(task, secret_variables([document], given={"given"}))), 1)
        self.assertEqual(wrong({"ansible.builtin.fail": {"msg": "it exited {{ hidden.rc }}"}}, {"hidden"}), [])
        good = {"name": "A task", "ansible.builtin.command": {"argv": ["login", "--server", "{{ lookup('env', 'OP_WORKS_FLEET_SERVER') }}"], "stdin": "{{ given }}"}, "no_log": True, "when": "given | length > 0"}
        self.assertEqual(wrong(good, {"given"}), [])


class MadeOnTheInstanceTest(unittest.TestCase):
    """PostgreSQL's password and Plausible's secret key: the commands themselves, in a folder of the test's own."""
    MADE = {"postgres": ("Make the password file", "/opt/postgres/.pgpass", 32, "999:999", 0o600),
            "plausible": ("Make its secret key", "{{ plausible_data_dir }}/secret_key_base", 48, "999:0", 0o400)}

    def command(self, role):
        name, path, *_ = self.MADE[role]
        (task,) = [task for task in tasks(read(ROOT / f"roles/{role}/tasks/main.yml")) if task.get("name") == name]
        command = task["ansible.builtin.command"]
        self.assertEqual((command["creates"], command["argv"][4], task.keys() & {"register", "changed_when", "check_mode"}), (path, path, set()))
        return command["argv"]

    def run_it(self, role, folder, path="", **changed):
        argv = self.command(role)
        argv[4], argv[6] = f"{folder}/made", f"{os.getuid()}:{os.getgid()}"
        argv[2] = changed.get("script", lambda script: script)(argv[2])
        return subprocess.run(argv, capture_output=True, text=True, check=False, env={"PATH": path + os.environ["PATH"]})

    def test_it_makes_the_file_and_returns_nothing(self):
        for role, (_, _, size, owner, mode) in self.MADE.items():
            with self.subTest(role), tempfile.TemporaryDirectory() as folder:
                self.assertEqual(self.command(role)[5:], [str(size), owner, f"0{mode:o}"])
                values = set()
                for _ in range(2):
                    done = self.run_it(role, folder)
                    self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))
                    file = Path(folder, "made")
                    self.assertRegex(file.read_text(), rf"\A[A-Za-z0-9+/]{{{size * 4 // 3},}}=*\Z")  # one line, with no newline after it
                    self.assertEqual((stat.S_IMODE(file.stat().st_mode), os.listdir(folder)), (mode, ["made"]))
                    values.add(file.read_text())
                    file.unlink()
                self.assertEqual(len(values), 2)

    def test_a_step_that_fails_leaves_nothing(self):
        for role in self.MADE:
            for program in ("openssl", "chown", "chmod", "mv"):
                for body in ("exit 1", *(["exit 0"] if program == "openssl" else [])):  # openssl that says nothing
                    with self.subTest(role=role, program=program, body=body), tempfile.TemporaryDirectory() as folder, tempfile.TemporaryDirectory() as programs:
                        Path(programs, program).write_text(f"#!/bin/sh\n{body}\n")
                        Path(programs, program).chmod(0o755)
                        done = self.run_it(role, folder, f"{programs}:")
                        self.assertNotEqual(done.returncode, 0)
                        self.assertEqual((done.stdout, os.listdir(folder)), ("", []))

    def test_told_to_stop_it_leaves_nothing(self):
        for role in self.MADE:
            with self.subTest(role), tempfile.TemporaryDirectory() as folder:
                done = self.run_it(role, folder, script=lambda script: script.replace('mv "$new"', 'kill -TERM $$\nmv "$new"'))
                self.assertEqual((done.returncode, done.stdout, os.listdir(folder)), (1, "", []))


if __name__ == "__main__":
    unittest.main()
