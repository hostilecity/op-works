"""What keeps a secret out of a run's log, held for every task in the playbooks and roles. The log masks each secret the run was
given, and no_log hides a task's result, but not everything: not the message of a module that fails, nor a program's name. So:

- a task with a secret in its options or its loop has no_log, and one of the modules whose messages were looked at;
- in it, the secret is only where that module never repeats it (PLACES), so in no path, address, argument or name;
- what is made at random on an instance isn't registered, since the log can't mask a value that the run wasn't given.

A secret is an environment variable the worker gives a run that NOT_SECRET doesn't name, a service's setting of type secret, what a
no_log task registered (but its status, and whether it changed), and any variable, or loop's item, made from one. A task whose
no_log is for a reason that no rule here sees is in HIDDEN."""
import copy
import os
import re
import stat
import subprocess
import tempfile
import unittest
import unittest.mock
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
COMMAND, COPY, SET_FACT, ASSERT, EXEC = "ansible.builtin.command", "ansible.builtin.copy", "ansible.builtin.set_fact", "ansible.builtin.assert", "community.docker.docker_container_exec"
# The options in which each module may be given a secret: what it says when it fails has none of them. Every option of set_fact is
# a variable. Look at a module's messages before adding it.
PLACES = {COMMAND: {"stdin"}, COPY: {"content"}, SET_FACT: None, ASSERT: {"that"}, EXEC: {"stdin", "env"},
          "ansible.builtin.fetch": set(), "ansible.builtin.script": set(), "ansible.builtin.slurp": set(), "ansible.builtin.uri": set()}
# Tasks that are given no secret, or only its length, and have no_log all the same: what they return may hold one.
HIDDEN = {
    "runner_read.yml": {"Read each runner's lines about its jobs", "Read the runners' version"},
    "tunnel_read.yml": {"Read cloudflared's metrics", "Read whether the tunnel is ready", "Read the tunnel's configuration", "Read what is in maintenance", "Read which routes are served",
                        "Read the journal's last lines", "Fetch the report to the worker"},
    "roles/postgres/tasks/main.yml": {"Check the password is set"},
    "roles/backup_agent/tasks/main.yml": {"Check the worker gave the bucket's settings"},
}
# Tasks that read what a no_log task returned, and keep only what has the shape of a job's line.
FILTERS = {"runner_read.yml": {"Gather each runner": {"runner_journal"}}}
# What the worker gives a run that is no secret. A new one is held to be a secret until it is named here.
NOT_SECRET = re.compile(r"OP_WORKS_(AGE_RECIPIENT|BACKUP_BUCKET|FLEET_HOST_ID|FLEET_SERVER|PG_[A-Z]+|RESTORE_[A-Z]+|TUNNEL_REPORT)")
# Made from one, but holds nothing of it: the tunnel's ID is in its DNS records, and of a runner's journal and version only what has
# the shape of a job's line or of a version is reported.
NOT_SECRET_VARIABLES = {"cloudflare_tunnel_id", "runner_report", "runner_version_text"}
# A lookup names its plugin, one of those in use. One of the environment gives one name, or how it starts and what follows that.
LOOKUP = re.compile(r"\b(?:lookup|query|q)\s*\(\s*(.*)", re.S)
PLUGIN = re.compile(r"""['"](?:ansible\.builtin\.)?(env|file|fileglob|pipe|template)['"]\s*,\s*(.*)""", re.S)
NAMED = r"""['"]([A-Z][A-Z0-9_]*)['"]\s*(~\s*(?:\w+|\([\w\s|.]+\))\s*)?\)"""
ENV = re.compile(NAMED)
PIPES = ("'date +%s')",)
# Programs and files that make a value at random.
RANDOM = re.compile(r"\bopenssl\s+(rand|gen\w+)|/dev/u?random|\bRANDOM\b|keygen|\bgenkey\b|\b(pwgen|makepasswd|mkpasswd|uuidgen|apg|xkcdpass)\b|/random/uuid|\bsecrets\.|\|\s*(random|shuffle)\b")
# A variable or a variable of the environment of which a condition asks only how long it is.
LENGTH = re.compile(rf"""(?:\blookup\(\s*['"](?:ansible\.builtin\.)?env['"]\s*,\s*{NAMED}|(?<![\w.])\w+)\s*\|\s*(?:default\(''\)\s*\|\s*)?length\s*>=?\s*[0-9]+""")
KEYWORDS = {"name", "when", "register", "loop", "loop_control", "become", "become_user", "changed_when", "failed_when", "check_mode", "no_log", "notify", "vars", "until",
            "retries", "delay", "timeout", "tags", "diff", "environment", "ignore_errors", "run_once", "delegate_to", "listen", "async", "poll", "args", "any_errors_fatal"}
# Of those, the ones whose own text is all that is ever printed (a condition's), and the ones looked at on their own.
QUIET = {"when", "changed_when", "failed_when", "until", "register", "no_log", "vars", "loop", "args"}
BLOCKS = ("block", "rescue", "always")
LISTS = (*BLOCKS, "tasks", "pre_tasks", "post_tasks", "handlers")


class Loader(yaml.SafeLoader):
    """Ansible's own tags (!unsafe, !vault) read as what they hold."""


Loader.add_multi_constructor("!", lambda loader, _tag, node: loader.construct_scalar(node))


def files():
    return sorted([*(path for path in ROOT.glob("*.yml") if path.name != "requirements.yml"), *ROOT.glob("roles/*/tasks/*.yml"), *ROOT.glob("roles/*/handlers/*.yml")])


def read(path):
    return yaml.load(path.read_text(), Loader)


DOCUMENTS = {str(path.relative_to(ROOT)): read(path) for path in files()}


def tasks(items):
    for item in items or []:
        inner = [key for key in LISTS if isinstance(item.get(key), list)]
        for key in inner:
            yield from tasks(item[key])
        if not inner and "hosts" not in item and "ansible.builtin.import_playbook" not in item:
            yield item


def around(items):
    """Every play and block, without what is in it."""
    for item in items or []:
        inner = [key for key in LISTS if isinstance(item.get(key), list)]
        if inner or "hosts" in item:
            yield {key: value for key, value in item.items() if key not in inner}
        for key in inner:
            yield from around(item[key])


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


def lookups(text):
    """Each lookup in text: the environment variable it reads and whether that is its whole name, or None and why it is refused."""
    at = 0
    while found := LOOKUP.search(text, at):
        at = found.start(1)
        plugin = PLUGIN.match(found[1])
        if not plugin:
            yield None, "a lookup that isn't one of those in use"
        elif plugin[1] == "pipe" and not plugin[2].startswith(PIPES):
            yield None, "a lookup of another program than those in use"
        elif plugin[1] == "env":
            name = ENV.match(plugin[2])
            yield (name[1], not name[2]) if name else (None, "a lookup of the environment that doesn't give one plain name")


def holds(value, secret):
    """The secrets named anywhere in value. secret: each one's name, with the fields of it that aren't one."""
    found = set()
    for text in strings(value):
        found |= {name for name, whole in lookups(text) if name and not (whole and NOT_SECRET.fullmatch(name))}
        for name, safe in secret.items():
            fields = "|".join(["rc", "status", *map(re.escape, safe)])
            if re.search(rf"\b{re.escape(name)}\b(?!\.(?:{fields})\b(?!\s*\())(?!\s+is\s+(?:not\s+)?(?:changed|failed|skipped|succeeded|defined)\b)", text):
                found.add(name)
    return found


def made(node):
    """Every variable set anywhere in node (vars, set_fact), with what it is made from."""
    if isinstance(node, dict):
        for key in ("vars", SET_FACT, "set_fact"):
            yield from (node[key].items() if isinstance(node.get(key), dict) else ())
        for inner in node.values():
            yield from made(inner)
    elif isinstance(node, list):
        for inner in node:
            yield from made(inner)


def spread(secret, pairs):
    """secret, and every variable of pairs made from one, however many steps away."""
    secret = dict(secret)
    while more := {name for name, value in pairs if name not in secret and name not in NOT_SECRET_VARIABLES and holds(value, secret)}:
        secret.update(dict.fromkeys(more, ()))
    return secret


def all_secrets(documents, defaults=(), given=()):
    registered = {task["register"] for document in documents for task in tasks(document) if task.get("no_log") is True and "register" in task}
    return spread(dict.fromkeys({*given, *registered}, ()), [*defaults, *(pair for document in documents for pair in made(document))])


def role_secrets():
    """The secrets of every role: what its settings and defaults say, and what its tasks make of them."""
    given, defaults = set(), []
    for path in ROOT.glob("roles/*/meta/console.yml"):
        given |= {f"{path.parts[-3]}_{name}" for name, setting in (read(path).get("inputs") or {}).items() if setting["type"] == "secret"}
    for path in [*ROOT.glob("roles/*/defaults/*.yml"), *ROOT.glob("roles/*/vars/*.yml")]:
        defaults += (read(path) or {}).items()
    return all_secrets(DOCUMENTS.values(), defaults, given)


def in_loop(task, secret):
    """The secrets as the task sees them: its loop's item is one too, but for the fields that are none in a loop that is written out."""
    loop = task.get("loop")
    if holds(loop, secret):
        rows = loop if isinstance(loop, list) and all(isinstance(row, dict) for row in loop) else []
        safe = [field for field in (set.intersection(*(set(row) for row in rows)) if rows else ()) if not holds([row[field] for row in rows], secret)]
        secret = {**secret, (task.get("loop_control") or {}).get("loop_var", "item"): safe}
    return spread(secret, list((task.get("vars") or {}).items()))


def wrong(task, secret, hidden=(), filters=()):
    """What in the task could put a secret into a log or a list of processes, or [] when nothing could."""
    name, found, quiet = module(task), [], task.get("no_log") is True
    secret = in_loop(task, {one: safe for one, safe in secret.items() if one not in filters})
    options = {**(task[name] if isinstance(task[name], dict) else {"a line of its own": task[name]}), **(task.get("args") or {})}
    if "no_log" in task and not quiet:
        found.append("no_log that isn't plainly true")
    if quiet and name not in PLACES:
        found.append(f"no_log with {name}")
    if not quiet and task.get("name") in hidden:
        found.append("no no_log, though what it returns may hold a secret")
    found += [f"with_ in place of loop: {key}" for key in task if key.startswith("with_")]
    found += [why for text in strings(task) for one, why in lookups(text) if one is None]
    if "register" in task and RANDOM.search(" ".join(strings([options, task.get("vars"), task.get("loop")]))):
        found.append("something made at random, and registered")
    for key, value in task.items():
        if key in KEYWORDS - QUIET and (names := holds(value, secret)):
            found.append(f"{', '.join(sorted(names))} in its {key}")
    if not quiet and (names := holds(task.get("loop"), secret)):
        found.append(f"{', '.join(sorted(names))} in its loop, and no no_log")
    places = PLACES.get(name, set())
    for key, value in options.items():
        if name == ASSERT and key == "that" and not quiet:
            value = [LENGTH.sub("", text) for text in strings(value)]  # a failure prints the condition itself, and no value
        if not (names := holds(value, secret)):
            continue
        if places is not None and key not in places:
            found.append(f"{', '.join(sorted(names))} in its {key}")
        elif not quiet:
            found.append(f"{', '.join(sorted(names))} in its {key}, and no no_log")
    return found


def check(file, task, secret):
    return wrong(task, secret, HIDDEN.get(file, ()), FILTERS.get(file, {}).get(task.get("name"), ()))


class SecretsStayHiddenTest(unittest.TestCase):
    def test_no_task_could_show_one(self):
        secret = role_secrets()
        self.assertEqual([f"{file}: {task.get('name')}: {said}" for file, items in DOCUMENTS.items() for task in tasks(items) for said in check(file, task, secret)], [])

    def test_no_play_or_block_gives_one_to_all_its_tasks(self):
        """Its environment is in each task's command, where ps shows it, and its name in the log."""
        secret, shown = role_secrets(), lambda one: {key: value for key, value in one.items() if key not in ("vars", "when", "roles")}
        self.assertEqual([f"{file}: {one.get('name')}: {names}" for file, items in DOCUMENTS.items() for one in around(items) if (names := holds(shown(one), secret))], [])
        self.assertEqual([f"{file}: {why}" for file, items in DOCUMENTS.items() for one in around(items) for text in strings(one) for name, why in lookups(text) if name is None], [])

    def test_it_knows_the_secrets_there_are(self):
        self.assertLessEqual({"postgres_app_password", "cloudflare_tunnel_credential", "fleet_agent_token", "postgres_set_password", "tunnel_read_config"}, set(role_secrets()))

    def test_every_module_and_exception_it_allows_is_in_use(self):
        self.assertEqual({module(task) for items in DOCUMENTS.values() for task in tasks(items) if task.get("no_log")}, set(PLACES))
        names = {file: {task.get("name") for task in tasks(items)} for file, items in DOCUMENTS.items()}
        for listed in (HIDDEN, FILTERS):
            self.assertEqual([(file, name) for file, those in listed.items() for name in those if name not in names[file]], [])

    def test_it_notices_each_real_no_log_taken_away(self):
        """The whole check again, on the files as they would be without it."""
        tried = 0
        for file, items in DOCUMENTS.items():
            for number, task in enumerate(tasks(items)):
                if not task.get("no_log"):
                    continue
                tried += 1
                with self.subTest(file=file, task=task["name"]):
                    without = copy.deepcopy(items)
                    changed = list(tasks(without))[number]
                    del changed["no_log"]
                    with unittest.mock.patch.dict(DOCUMENTS, {file: without}):
                        self.assertNotEqual(check(file, changed, role_secrets()), [])
        self.assertGreater(tried, 15)

    def test_it_notices_a_value_made_on_the_instance_and_returned(self):
        """As both roles did it: made and registered by one task, and written by the next."""
        for size, name in ((32, "postgres_generated_password"), (48, "plausible_generated_secret")):
            makes = {"name": "Generate it", COMMAND: f"openssl rand -base64 {size}", "register": name, "changed_when": False, "check_mode": False, "no_log": True}
            writes = {"name": "Write it", COPY: {"content": f"{{{{ {name}.stdout }}}}", "dest": "/x", "mode": "0600"}, "no_log": True}
            secret = all_secrets([[makes, writes]])
            self.assertEqual((wrong(makes, secret), wrong(writes, secret)), (["something made at random, and registered"], []))
            del writes["no_log"]
            self.assertEqual(wrong(writes, secret), [f"{name} in its content, and no no_log"])

    # Each is one task in a block of a play that makes `made` from the secret `given`, after a no_log task that registered `hidden`.
    TOKEN = "{{ lookup('ansible.builtin.env', 'OP_WORKS_NEW_TOKEN_' ~ n) }}"
    ROWS = [{"name": "a", "content": "{{ given }}"}, {"name": "b", "content": "plain"}]
    WRONG = {
        "no no_log": [
            {COPY: {"content": "{{ given }}", "dest": "/x"}}, {COMMAND: {"argv": ["login"], "stdin": TOKEN}}, {EXEC: {"container": "x", "argv": ["x"], "env": {"P": "{{ made }}"}}},
            {SET_FACT: {"other": "{{ hidden.stdout }}"}}, {ASSERT: {"that": ["given == 'x'"]}}, {ASSERT: {"that": "given | length > 0 and given is match('x')"}},
            {COPY: {"content": "{{ item }}", "dest": "/x"}, "loop": ["{{ given }}"]}, {COMMAND: {"argv": ["true"]}, "loop": "{{ hidden.stdout_lines }}"},
            {COPY: {"content": "{{ given }}", "dest": "/x"}, "no_log": False}, {COPY: {"content": "{{ given }}", "dest": "/x"}, "no_log": "{{ quiet }}"},
            {"ansible.builtin.template": {"src": "x", "dest": "/x"}, "vars": {"mine": "{{ given }}"}, "loop": ["{{ mine }}"]}],
        "a module that wasn't looked at": [{"ansible.builtin.shell": "true", "no_log": True}, {"ansible.builtin.lineinfile": {"path": "/x", "line": "{{ given }}"}, "no_log": True}],
        "in a message": [
            {"ansible.builtin.debug": {"msg": "it is {{ made }}"}}, {"ansible.builtin.debug": {"var": "made"}}, {"ansible.builtin.debug": {"msg": "it said {{ hidden.stdout }}"}},
            {"ansible.builtin.fail": {"msg": TOKEN}}, {ASSERT: {"that": ["true"], "fail_msg": "{{ given }} is wrong"}, "no_log": True},
            {ASSERT: {"that": ["true"], "success_msg": "{{ hostvars.here.given }}"}, "no_log": True}],
        "in another option": [
            {COMMAND: {"argv": ["login", "--password", "{{ given | quote }}"]}, "no_log": True}, {COMMAND: {"argv": ["{{ made }}"]}, "no_log": True}, {COMMAND: "login {{ given }}", "no_log": True},
            {COMMAND: {"argv": ["x"], "chdir": "/{{ given }}"}, "no_log": True}, {COMMAND: {"argv": ["x"], "creates": "/{{ given }}"}, "no_log": True}, {COMMAND: None, "args": {"cmd": TOKEN}, "no_log": True},
            {COPY: {"content": "x", "dest": "/{{ given }}"}, "no_log": True}, {COPY: {"content": "x", "dest": "/x", "mode": "{{ given }}"}, "no_log": True}, {COPY: {"src": "{{ given }}", "dest": "/x"}, "no_log": True},
            {EXEC: {"container": "x", "argv": ["psql", "{{ given }}"]}, "no_log": True}, {"ansible.builtin.uri": {"url": "https://x/{{ given }}"}, "no_log": True},
            {"ansible.builtin.uri": {"url": "https://x", "headers": {"Authorization": "{{ given }}"}}, "no_log": True}, {"ansible.builtin.slurp": {"src": "/{{ given }}"}, "no_log": True}],
        "beside its options": [
            {COMMAND: {"argv": ["x"]}, "name": "Log in with {{ given }}", "no_log": True}, {COMMAND: {"argv": ["x"]}, "environment": {"TOKEN": TOKEN}, "no_log": True},
            {COMMAND: {"argv": ["x"]}, "become_user": "{{ given }}", "no_log": True}, {COPY: {"content": "{{ item.content }}", "dest": "/x"}, "loop": ROWS, "loop_control": {"label": "{{ item }}"}, "no_log": True}],
        "a loop's item": [
            {COPY: {"content": "x", "dest": "/{{ item.content }}"}, "loop": ROWS, "no_log": True}, {COPY: {"content": "x", "dest": "/{{ item }}"}, "loop": ROWS, "no_log": True},
            {COPY: {"content": "x", "dest": "/{{ item['name'] }}"}, "loop": "{{ made }}", "no_log": True}, {COPY: {"content": "x", "dest": "/{{ item.name }}"}, "loop": "{{ made }}", "no_log": True},
            {COPY: {"content": "x", "dest": "/{{ one }}"}, "loop": ["{{ given }}"], "loop_control": {"loop_var": "one"}, "no_log": True},
            {COPY: {"content": "x", "dest": "/{{ mine }}"}, "vars": {"mine": "{{ item.content }}"}, "loop": ROWS, "no_log": True}],
        "a lookup": [
            {COMMAND: {"argv": ["x"], "stdin": "{{ lookup('env', which) }}"}, "no_log": True}, {COMMAND: {"argv": ["x"], "stdin": "{{ lookup('env', 'OP_WORKS_BACKUP_BUCKET', 'OP_WORKS_NEW_KEY') }}"}, "no_log": True},
            {COMMAND: {"argv": ["x"], "stdin": "{{ query('env', *names) }}"}, "no_log": True}, {COMMAND: {"argv": ["x"], "stdin": "{{ lookup(plugin, 'x') }}"}, "no_log": True},
            {COMMAND: {"argv": ["x"], "stdin": "{{ lookup('pipe', 'printenv OP_WORKS_NEW_KEY') }}"}, "no_log": True}, {COMMAND: {"argv": ["x"], "stdin": "{{ lookup('password', '/dev/null') }}"}, "no_log": True},
            {"ansible.builtin.debug": {"msg": "{{ lookup('env', 'OP_WORKS_BACKUP_BUCKET' ~ '_KEY') }}"}}, {"ansible.builtin.debug": {"msg": "{{ lookup('env', 'OP_WORKS_BACKUP_BUCKET' ~ more) }}"}},
            {COPY: {"content": "{{ item }}", "dest": "/x"}, "with_env": ["OP_WORKS_NEW_KEY"], "no_log": True}],
        "made at random": [{COMMAND: {"argv": argv}, "register": "x", "no_log": True} for argv in (
            ["openssl", "rand", "-hex", "32"], ["sh", "-c", "head -c 32 /dev/urandom | base64"], ["sh", "-c", "openssl  rand 9 | base64"], ["age-keygen"], ["wg", "genkey"], ["uuidgen"],
            ["python3", "-c", "import secrets; print(secrets.token_hex())"])]}
    RIGHT = [
        {COMMAND: {"argv": ["login", "--server", "{{ lookup('env', 'OP_WORKS_FLEET_SERVER') }}"], "stdin": "{{ given }}"}, "no_log": True, "when": "given | length > 0"},
        {"ansible.builtin.fail": {"msg": "it exited {{ hidden.rc }}"}, "when": "hidden is failed"}, {ASSERT: {"that": ["given | default('') | length > 0", "lookup('env', 'OP_WORKS_NEW_KEY') | length >= 32"], "fail_msg": "it isn't set"}},
        {COPY: {"content": "{{ item.content }}", "dest": "/{{ item.name }}"}, "loop": ROWS, "loop_control": {"label": "{{ item.name }}"}, "no_log": True}, {COMMAND: {"argv": ["openssl", "rand", "-out", "/x", "32"]}}]

    def said(self, task):
        document = [{"hosts": "all", "vars": {"made": "{{ given | b64encode }}"}, "tasks": [{COMMAND: "true", "register": "hidden", "no_log": True}, {"block": [{"name": "A task", **task}]}]}]
        return wrong(list(tasks(document))[1], all_secrets([document], given={"given"}))

    def test_it_finds_each_kind_of_mistake_and_no_other(self):
        for kind, those in self.WRONG.items():
            for task in those:
                with self.subTest(kind, task=task):
                    self.assertNotEqual(self.said(task), [])
        for task in self.RIGHT:
            with self.subTest(task=task):
                self.assertEqual(self.said(task), [])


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
            for program in ("mktemp", "openssl", "chown", "chmod", "sync", "mv"):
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
