"""The keys on an instance (SSH-KEYS): roles/ssh_keys/files/opw-ssh-keys.py against a folder that stands in for its state and a
home, with systemd and sshd answered here. Nothing here touches this machine's own keys."""
import contextlib
import importlib.util
import io
import json
import os
import pwd
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("opw_ssh_keys", ROOT / "roles/ssh_keys/files/opw-ssh-keys.py")
opw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(opw)

BODY = {name: "AAAAC3NzaC1lZDI1NTE5AAAAI" + letter * 43 for name, letter in {"laptop": "A", "console": "B", "deploy": "C", "friend": "D"}.items()}
KEY = {name: f"ssh-ed25519 {body} {name}" for name, body in BODY.items()}


class Instance:
    """A user's home, and what systemd and sshd answer."""

    def __init__(self, folder):
        self.home, self.state = Path(folder, "home"), Path(folder, "state")
        self.home.mkdir()
        self.file = self.home / ".ssh/authorized_keys"
        self.enabled = self.timer = False
        self.refuses, self.files, self.sshd = False, ".ssh/authorized_keys .ssh/authorized_keys2", 0
        me = os.getuid(), os.getgid()
        self.entry = pwd.struct_passwd(("engineer", "x", *me, "", str(self.home), "/bin/sh"))

    def has(self, *lines, name="authorized_keys"):
        self.file.parent.mkdir(mode=0o700, exist_ok=True)
        (self.file.parent / name).write_text("".join(f"{line}\n" for line in lines))
        (self.file.parent / name).chmod(0o644)

    def lines(self):
        return self.file.read_text().splitlines()

    def run(self, *argv):
        code, out = 0, ""
        if argv[0] == "/usr/sbin/sshd":
            code, out = self.sshd, f"port 22\nauthorizedkeysfile {self.files}\n"
        elif argv[1] in ("enable", "disable"):
            self.enabled = argv[1] == "enable" and not self.refuses
        elif argv[1] in ("restart", "stop"):
            self.timer = argv[1] == "restart"
        elif argv[1] == "is-enabled":
            code = 0 if self.enabled else 1
        elif argv[1] == "is-active":
            code = 0 if self.timer else 3
        return subprocess.CompletedProcess(argv, code, out, "bad line" if code else "")

    def call(self, *argv, asked=None):
        out, err = io.StringIO(), io.StringIO()

        def getpwnam(name):
            if name != "engineer":
                raise KeyError(name)
            return self.entry

        with (mock.patch.object(opw, "run", self.run), mock.patch.object(opw, "STATE", str(self.state)), mock.patch.object(opw.pwd, "getpwnam", getpwnam),
              mock.patch.object(opw.os, "fchown"), mock.patch.object(opw.os, "chown"), mock.patch.object(opw.sys, "stdin", io.StringIO(json.dumps(asked))),
              contextlib.redirect_stdout(out), contextlib.redirect_stderr(err)):
            code = opw.main(list(argv))
        said = out.getvalue()
        if said.startswith(opw.MARKER):
            self.report = said.splitlines()
            parts = [json.loads(line.removeprefix(opw.MARKER)) for line in self.report]
            said = {**parts[0], "keys": [key for part in parts for key in part["keys"]]}
        return code, said, err.getvalue().strip()

    def put(self, *names, user="engineer", removed=()):
        return self.call("put", asked={"user": user, "keys": [KEY.get(name, name) for name in names], "removed": [opw.fingerprint(KEY[name]) for name in removed]})

    def waits(self):
        return self.enabled, self.timer, (self.state / "pending.json").exists()


class SshKeys(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.one = Instance(folder.name)

    def test_adds_what_is_missing_and_leaves_every_other_line(self):
        by_hand = ["# mine", "", KEY["friend"], KEY["console"].replace("console", "another name"), 'from="10.0.0.1",command="echo \\"a b\\"" ' + KEY["friend"].replace("D", "E")]
        self.one.has(*by_hand)
        code, said, _ = self.one.put("laptop", "console", "deploy")
        self.assertEqual((code, said["changed"], self.one.waits()), (0, True, (True, True, True)))
        self.assertEqual(self.one.lines(), [*by_hand, KEY["laptop"], KEY["deploy"]])
        self.assertEqual(self.one.file.stat().st_mode & 0o777, 0o644)
        self.assertEqual([key["comment"] for key in said["keys"]], ["friend", "another name", "friend", "laptop", "deploy"])
        self.assertTrue(all(key["fingerprint"].startswith("SHA256:") for key in said["keys"]))
        self.assertEqual(self.one.call("keep", said["token"])[0], 0)
        self.assertEqual(self.one.waits(), (False, False, False))
        code, said, _ = self.one.put("laptop", "console", "deploy") # again: nothing to change, and nothing waits
        self.assertEqual((code, said["changed"], said["token"], self.one.waits()), (0, False, None, (False, False, False)))

    def test_a_wanted_key_with_options_or_twice_becomes_one_plain_line(self):
        self.one.has('command="false" ' + KEY["laptop"], KEY["console"], KEY["console"] + " again")
        self.one.put("laptop", "console")
        self.assertEqual(self.one.lines(), [KEY["console"], KEY["laptop"]])

    def test_undoes_itself_unless_it_is_kept(self):
        self.one.has(KEY["friend"])
        token = self.one.put("laptop")[1]["token"]
        self.assertEqual(self.one.call("undo"), (0, "The console didn't sign in again, so the keys are as they were.\n", ""))
        self.assertEqual((self.one.lines(), self.one.waits()), ([KEY["friend"]], (False, False, False)))
        self.assertEqual(self.one.call("keep", token), (1, "", "the change was undone already"))
        self.assertEqual(self.one.call("undo"), (0, "", "")) # as at every later start

    def test_a_home_with_no_file_has_none_again(self):
        self.one.put("laptop")
        self.assertEqual((self.one.lines(), self.one.file.stat().st_mode & 0o777, self.one.file.parent.stat().st_mode & 0o777), ([KEY["laptop"]], 0o600, 0o700))
        self.one.call("undo")
        self.assertFalse(self.one.file.exists())

    def test_another_put_first_undoes_the_one_nobody_kept(self):
        self.one.has(KEY["friend"])
        first = self.one.put("laptop")[1]["token"]
        second = self.one.put("deploy")[1]["token"]
        self.assertEqual(self.one.lines(), [KEY["friend"], KEY["deploy"]])
        self.assertEqual((self.one.call("keep", first)[0], self.one.call("keep", second)[0]), (1, 0))

    def test_never_keeps_a_file_that_someone_changed_and_loses_nothing_of_it(self):
        self.one.has(KEY["friend"])
        token = self.one.put("laptop")[1]["token"]
        self.one.has(KEY["friend"], KEY["deploy"])
        self.assertEqual(self.one.call("keep", token), (1, "", "authorized_keys was changed since, so the console's change is taken out again"))
        self.assertEqual(self.one.waits(), (True, True, True))

    def test_the_undo_keeps_what_someone_added_since(self):
        limited = 'from="10.0.0.1" ' + KEY["console"]
        self.one.has(KEY["friend"], limited)
        self.one.put("laptop", "console")
        self.one.has(*self.one.lines(), KEY["deploy"], "# mine")
        self.one.call("undo")
        self.assertEqual((self.one.lines(), self.one.waits()), ([KEY["friend"], KEY["deploy"], "# mine", limited], (False, False, False)))

    def test_the_undo_keeps_what_someone_added_to_a_file_that_was_not_there(self):
        self.one.put("laptop")
        self.one.has(*self.one.lines(), KEY["deploy"])
        self.one.call("undo")
        self.assertEqual(self.one.lines(), [KEY["deploy"]])

    def test_only_a_line_feed_ends_a_line(self):
        odd = f"{KEY['friend']}\r\n{KEY['deploy']} one\u2028two\x0bthree\n".encode()
        self.one.file.parent.mkdir()
        self.one.file.write_bytes(odd)
        _, said, _ = self.one.put("laptop")
        self.assertEqual(self.one.file.read_bytes(), odd + f"{KEY['laptop']}\n".encode())
        self.assertEqual(len(said["keys"]), 3)
        self.one.call("undo")
        self.assertEqual(self.one.file.read_bytes(), odd)

    def test_many_keys_are_reported_in_lines_the_log_keeps_whole(self):
        many = [f"ssh-ed25519 {opw.base64.b64encode(bytes([i]) * 51).decode()} {'\u00e9\\' * 60}" for i in range(90)]
        self.one.has(*many)
        _, said, _ = self.one.put("laptop")
        self.assertEqual(len(said["keys"]), 91)
        self.assertEqual([json.loads(line.removeprefix(opw.MARKER))["part"] for line in self.one.report], list(range(1, len(self.one.report) + 1)))
        self.assertLess(max(len(json.dumps(line)) for line in self.one.report), 3500)

    def test_changes_nothing_without_an_undo(self):
        self.one.has(KEY["friend"])
        self.one.refuses = True
        self.assertEqual(self.one.put("laptop"), (1, "", "systemd didn't take the undo, so nothing was changed"))
        self.assertEqual((self.one.lines(), self.one.waits()), ([KEY["friend"]], (False, False, False)))

    def test_changes_nothing_when_the_file_changed_under_it(self):
        self.one.has(KEY["friend"])
        undo = opw.set_undo

        def meanwhile():
            undo()
            self.one.has(KEY["friend"], KEY["deploy"])

        with mock.patch.object(opw, "set_undo", meanwhile):
            self.assertEqual(self.one.put("laptop")[2], "authorized_keys changed at the same moment, so nothing was changed")
        self.assertEqual((self.one.lines(), self.one.waits()), ([KEY["friend"], KEY["deploy"]], (False, False, False)))

    def test_refuses_what_it_can_t_be_sure_of(self):
        self.assertEqual(self.one.put("laptop", user="nobody-here")[2], "there is no user nobody-here here")
        self.one.files = "/etc/ssh/keys/%u"
        self.assertIn("its AuthorizedKeysFile was changed", self.one.put("laptop")[2])
        self.one.files, self.one.sshd = "%h/.ssh/authorized_keys", 255
        self.assertIn("sshd's settings can't be read", self.one.put("laptop")[2])
        self.one.sshd = 0
        for bad in ("", "# x", 'command="x" ' + KEY["laptop"], KEY["laptop"] + "\n" + KEY["friend"], "ssh-ed25519 !!!", "command"):
            self.assertEqual(self.one.put(bad)[2], "the list isn't one of plain public keys", bad)
        self.assertEqual(self.one.call("put", asked={"user": "engineer", "keys": []})[0], 1)
        self.assertEqual(self.one.call("what")[2], "put, keep TOKEN, undo or read USER")
        self.one.file.parent.mkdir()
        self.one.file.symlink_to("/dev/null")
        self.assertIn("isn't a plain file", self.one.put("laptop")[2])
        self.one.file.unlink()
        self.one.file.parent.rmdir()
        self.one.file.parent.write_text("")
        self.assertEqual(self.one.put("laptop")[0], 1)
        self.assertEqual(self.one.waits(), (False, False, False))

    def test_takes_a_key_off_wherever_sshd_reads_it_and_nothing_else(self):
        kept = ["# mine", KEY["friend"], KEY["console"]]
        self.one.has(kept[0], 'from="10.0.0.1" ' + KEY["deploy"], kept[1], KEY["deploy"].replace(" deploy", " by hand"), kept[2])
        self.one.has(KEY["deploy"], "# second", KEY["laptop"], name="authorized_keys2")
        second = self.one.file.parent / "authorized_keys2"
        before = self.one.file.read_text(), second.read_text()
        code, said, _ = self.one.put("console", removed=["deploy"])
        self.assertEqual((code, said["changed"], self.one.lines(), second.read_text()), (0, True, kept, f"# second\n{KEY['laptop']}\n"))
        self.assertEqual([key["comment"] for key in said["keys"]], ["friend", "console", "laptop"])
        self.one.call("undo") # nobody signed in: both files are as they were
        self.assertEqual((self.one.file.read_text(), second.read_text(), self.one.waits()), (*before, (False, False, False)))
        token = self.one.put("console", removed=["deploy"])[1]["token"]
        self.assertEqual((self.one.call("keep", token)[0], self.one.lines(), second.stat().st_mode & 0o777), (0, kept, 0o644))
        self.assertFalse(self.one.put("console", removed=["deploy"])[1]["changed"])
        self.one.has(*kept) # only in the second file
        self.one.has(KEY["deploy"], name="authorized_keys2")
        token = self.one.put("console", removed=["deploy"])[1]["token"]
        second.write_text("# added since\n")
        self.assertEqual(self.one.call("keep", token)[0], 1)
        self.one.call("undo")
        self.assertEqual(second.read_text(), f"# added since\n{KEY['deploy']}\n")
        self.assertEqual(self.one.put("console", removed=["console"]), (1, "", "a key can't be both added and taken off"))

    def test_reading_changes_nothing_and_leaves_nothing(self):
        self.one.has(KEY["friend"])
        code, said, _ = self.one.call("read", "engineer")
        self.assertEqual((code, said["changed"], said["token"], [key["comment"] for key in said["keys"]]), (0, False, None, ["friend"]))
        self.assertEqual((self.one.lines(), self.one.waits(), self.one.state.exists()), ([KEY["friend"]], (False, False, False), False))
        self.one.put("laptop")
        self.assertEqual(self.one.call("read", "engineer"), (1, "", "a change of its keys is waiting to be kept"))

    def test_says_which_keys_options_limit(self):
        self.one.has('from="10.0.0.1" ' + KEY["friend"], 'command="true" ' + KEY["deploy"], KEY["laptop"])
        self.one.has(KEY["deploy"], name="authorized_keys2")
        self.assertEqual([key["limited"] for key in self.one.call("read", "engineer")[1]["keys"]], [True, False, False])

    def test_reads_every_file_sshd_reads(self):
        self.one.has(KEY["laptop"])
        self.one.has(KEY["friend"], "not a key", "ssh-ed25519 !!! x", KEY["laptop"], name="authorized_keys2")
        self.assertEqual([key["comment"] for key in self.one.put("laptop")[1]["keys"]], ["laptop", "friend"])


if __name__ == "__main__":
    unittest.main()
