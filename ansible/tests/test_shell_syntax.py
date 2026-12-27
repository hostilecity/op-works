"""Every shell command in the playbooks and roles parses, as the shell gets it once YAML has folded its lines. A folded line that
is indented more than its neighbours keeps its line break, which cut a command in restore.yml in two: every restore failed."""
import re
import subprocess
import unittest
from pathlib import Path

import yaml

ANSIBLE = Path(__file__).resolve().parents[1]


class Folded(str):
    """What YAML folded: a line break left in it is one that nobody wrote for the shell."""


class Loader(yaml.SafeLoader):
    """Ansible's own tags (!unsafe, !vault) read as what they hold."""


Loader.add_multi_constructor("!", lambda loader, _tag, node: loader.construct_scalar(node))
Loader.add_constructor("tag:yaml.org,2002:str", lambda loader, node: (Folded if node.style == ">" else str)(loader.construct_scalar(node)))
# A line may end here in the middle of a command, or after a whole one.
ENDS = re.compile(r"(;|\||&&|\b(then|do|else))$")


def commands(node, where, known=None):
    """The task's name, its command and its shell, for each shell task anywhere in node, with the play's and task's own variables."""
    known = known or {}
    if isinstance(node, dict):
        known = {**known, **{name: value for name, value in (node.get("vars") or {}).items() if isinstance(value, str)}}
        for key in ("ansible.builtin.shell", "shell"):
            if key in node:
                shell = node[key] if isinstance(node[key], dict) else {"cmd": node[key]}
                yield f"{where}: {node.get('name')}", shell.get("cmd") or shell.get("_raw_params"), shell.get("executable", "/bin/sh"), known
        argv = (node.get("ansible.builtin.command") or {}).get("argv") if isinstance(node.get("ansible.builtin.command"), dict) else None
        if isinstance(argv, list) and len(argv) > 2 and argv[0] in ("sh", "bash", "/bin/sh", "/bin/bash") and re.fullmatch(r"-[a-z]*c", str(argv[1])):
            yield f"{where}: {node.get('name')}", argv[2], argv[0], known
        for value in node.values():
            yield from commands(value, where, known)
    elif isinstance(node, list):
        for value in node:
            yield from commands(value, where, known)


def put_in(command, known):
    """With the variables that are whole commands or parts of one where they are used. One of them folded, the whole is."""
    folded = isinstance(command, Folded)
    for name, value in known.items():
        used = re.sub(r"\{\{ " + re.escape(name) + r" \}\}", lambda _: value, command)
        folded, command = folded or (used != command and isinstance(value, Folded)), used
    return (Folded if folded else str)(command)


def broken(command):
    """The first line of a folded command that ends where no command does."""
    lines = [line.strip() for line in plain(command).strip().split("\n")]
    return next((line for line in lines[:-1] if line and not ENDS.search(line)), None) if isinstance(command, Folded) else None


def plain(command):
    """Without Jinja: an expression as a word, a statement as nothing. Braces for docker's own templates stay."""
    command = command.replace("{{ '{{' }}", "\0").replace("{{ '}}' }}", "\1")
    command = re.sub(r"\{\{.*?\}\}", "word", re.sub(r"\{[%#].*?[%#]\}", "", command, flags=re.S), flags=re.S)
    return command.replace("\0", "{{").replace("\1", "}}")


class ShellSyntaxTest(unittest.TestCase):
    def test_every_shell_command_parses(self):
        found = []
        for file in sorted([*ANSIBLE.glob("*.yml"), *ANSIBLE.glob("roles/*/tasks/*.yml"), *ANSIBLE.glob("roles/*/handlers/*.yml")]):
            for document in yaml.load_all(file.read_text(), Loader):
                found += commands(document, file.relative_to(ANSIBLE))
        self.assertGreater(len(found), 20, "it read the tasks")
        for name, command, shell, known in found:
            with self.subTest(name):
                command = put_in(command, known)
                self.assertIsNone(broken(command), plain(command))
                parsed = subprocess.run(["bash" if "bash" in shell else "sh", "-n"], input=plain(command), capture_output=True, text=True)
                self.assertEqual((parsed.returncode, parsed.stderr), (0, ""), plain(command))
                # Parses, but the rest of the line above would run as a command of its own.
                cut = re.search(r"^(?!.*\\\n).*\n\s*(-{1,2}[a-z]|\||&&|<|>)", re.sub(r"\\\n", " ", plain(command)), re.M)
                self.assertIsNone(cut, plain(command))

    def test_every_script_template_parses(self):
        scripts = sorted([*ANSIBLE.glob("roles/*/templates/*.sh.j2"), *ANSIBLE.glob("sh/*.sh")])
        self.assertGreater(len(scripts), 2)
        for file in scripts:
            with self.subTest(str(file.relative_to(ANSIBLE))):
                text = file.read_text()
                shell = "bash" if "bash" in text.split("\n")[0] or file.suffix == ".sh" else "sh"
                parsed = subprocess.run([shell, "-n"], input=plain(text), capture_output=True, text=True)
                self.assertEqual((parsed.returncode, parsed.stderr), (0, ""), plain(text))

    def test_a_folded_line_that_is_cut_is_found(self):
        folded = lambda text: next(yaml.load_all(text, Loader))["cmd"]
        self.assertEqual(broken(folded("cmd: >-\n  if true; then\n    psql --quiet\n    --dbname=app;\n  fi")), "psql --quiet")
        self.assertIsNone(broken(folded("cmd: >-\n  if true; then\n    psql --quiet;\n  fi")))
        self.assertIsNone(broken(folded("cmd: |\n  psql \\\n    --quiet\n  true")))
        self.assertEqual(broken(put_in("{{ it }}", {"it": folded("cmd: >-\n  true\n    false\n  true")})), "true")


if __name__ == "__main__":
    unittest.main()
