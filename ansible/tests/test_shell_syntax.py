"""Every shell command in the playbooks and roles parses, as the shell gets it once YAML has folded its lines. A folded line that
is indented more than its neighbours keeps its line break, which cut a command in restore.yml in two: every restore failed."""
import re
import subprocess
import unittest
from pathlib import Path

import yaml

ANSIBLE = Path(__file__).resolve().parents[1]


class Loader(yaml.SafeLoader):
    """Ansible's own tags (!unsafe, !vault) read as what they hold."""


Loader.add_multi_constructor("!", lambda loader, _tag, node: loader.construct_scalar(node))


def commands(node, where):
    """The task's name, its command and its shell, for each shell task anywhere in node."""
    if isinstance(node, dict):
        for key in ("ansible.builtin.shell", "shell"):
            if key in node:
                shell = node[key] if isinstance(node[key], dict) else {"cmd": node[key]}
                yield f"{where}: {node.get('name')}", shell.get("cmd") or shell.get("_raw_params"), shell.get("executable", "/bin/sh")
        argv = (node.get("ansible.builtin.command") or {}).get("argv") if isinstance(node.get("ansible.builtin.command"), dict) else None
        if isinstance(argv, list) and len(argv) > 2 and argv[0] in ("sh", "bash", "/bin/sh", "/bin/bash") and re.fullmatch(r"-[a-z]*c", str(argv[1])):
            yield f"{where}: {node.get('name')}", argv[2], argv[0]
        for value in node.values():
            yield from commands(value, where)
    elif isinstance(node, list):
        for value in node:
            yield from commands(value, where)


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
        for name, command, shell in found:
            with self.subTest(name):
                parsed = subprocess.run(["bash" if "bash" in shell else "sh", "-n"], input=plain(command), capture_output=True, text=True)
                self.assertEqual((parsed.returncode, parsed.stderr), (0, ""), plain(command))
                # Parses, but the rest of the line above would run as a command of its own.
                cut = re.search(r"^(?!.*\\\n).*\n\s*(-{1,2}[a-z]|\||&&|<|>)", re.sub(r"\\\n", " ", plain(command)), re.M)
                self.assertIsNone(cut, plain(command))


if __name__ == "__main__":
    unittest.main()
