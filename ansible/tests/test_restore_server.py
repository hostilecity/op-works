"""The restored server of restore.yml and restore_test.yml (P5-RUNS): with hot_standby on, PostgreSQL stops recovery when
max_connections is lower than the original's ("recovery aborted because of insufficient parameter settings"), which
stopped shadetree's restore test (2026-12-22)."""

import json
import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.plugins.loader import init_plugin_loader
from ansible.template import Templar, trust_as_template

ANSIBLE = Path(__file__).resolve().parent.parent


def tasks(name):
    play = yaml.safe_load((ANSIBLE / name).read_text())[0]
    found = []
    for task in play["tasks"]:
        found += task.get("block", []) if "block" in task else [task]
    return found


class RestoredServerTest(unittest.TestCase):
    def servers(self, name):
        """The arguments after the image of each docker run that starts pgBackRest's restored server."""
        started = []
        for task in tasks(name):
            argv = (task.get("ansible.builtin.command") or {}).get("argv")
            if isinstance(argv, list) and "--detach" in argv and "op-works/postgres-pgbackrest:17" in argv:
                started.append(argv[argv.index("op-works/postgres-pgbackrest:17") + 1 :])
        return started

    def test_recovers_with_fewer_connections_than_the_original(self):
        for name in ("restore.yml", "restore_test.yml"):
            with self.subTest(name):
                (server,) = self.servers(name)
                self.assertIn("max_connections=20", server)
                self.assertEqual(server[server.index("hot_standby=off") - 1], "-c")
                self.assertIn("archive_mode=off", server)

    def test_a_stopped_server_ends_the_wait(self):
        for name, register in (("restore.yml", "restore_recovery"), ("restore_test.yml", "restore_ready")):
            with self.subTest(name):
                (wait,) = [task for task in tasks(name) if task.get("register") == register]
                self.assertIn("|| exit 3;", wait["ansible.builtin.shell"]["cmd"])
                self.assertTrue(wait["until"].startswith(f"{register}.rc == 3 or "))

    def message(self, name, lines, rc=3):
        """The fail task's message for a container log of these lines."""
        register = {"restore.yml": "restore_recovery", "restore_test.yml": "restore_ready"}[name]
        (fail,) = [task for task in tasks(name) if "restore_why" in task.get("vars", {})]
        variables = {key: trust_as_template(value) for key, value in fail["vars"].items()}
        variables |= {"restore_logs": {"stdout_lines": [], "stderr_lines": lines}, "restore_time": "", register: {"rc": rc, "stdout": ""}}
        return Templar(loader=DataLoader(), variables=variables).template(trust_as_template(fail["ansible.builtin.fail"]["msg"]))

    def test_says_why_the_server_stopped(self):
        # PostgreSQL's own log of shadetree's case, with the lines it always adds after the reason.
        log = [
            "LOG:  starting archive recovery",
            "FATAL:  the database system is not yet accepting connections",
            "DETAIL:  Hot standby mode is disabled.",
            "FATAL:  recovery aborted because of insufficient parameter settings",
            "DETAIL:  max_connections = 20 is a lower setting than on the primary server, where its value was 100.",
            "HINT:  You can restart the server after making the necessary configuration changes.",
            "LOG:  startup process (PID 29) exited with exit code 1",
            "LOG:  terminating any other active server processes",
            "LOG:  shutting down due to startup process failure",
            "LOG:  database system is shut down",
        ]
        for name in ("restore.yml", "restore_test.yml"):
            with self.subTest(name):
                self.assertTrue(self.message(name, log).endswith(": " + " / ".join(log[3:6])), self.message(name, log))
                # Still recovering when the wait ran out: how far it got, without the answers to the wait's questions.
                waiting = self.message(name, ["LOG:  redo starts at 0/2000028", *log[1:3] * 20], rc=1)
                self.assertTrue(waiting.endswith(": LOG:  redo starts at 0/2000028"), waiting)
                self.assertIsInstance(self.message(name, []), str)


class BackupForATimeTest(unittest.TestCase):
    """The backup restore.yml takes for a point in time: pgBackRest's own choice is the newest when none is from before it."""

    @classmethod
    def setUpClass(cls):
        init_plugin_loader()

    def render(self, text, time, info, rc=0):
        play = yaml.safe_load((ANSIBLE / "restore.yml").read_text())[0]
        variables = {key: trust_as_template(value) for key, value in play["vars"].items() if isinstance(value, str) and key.startswith("restore_") and "lookup(" not in value}
        variables |= {"restore_time": time, "restore_info": {"rc": rc, "stdout": info if isinstance(info, str) else json.dumps(info)}}
        return Templar(loader=DataLoader(), variables=variables).template(trust_as_template(text))

    def chosen(self, time, info, rc=0):
        return self.render("{{ restore_set }}", time, info, rc)

    def said(self, info, rc=0):
        (stop,) = [task for task in tasks("restore.yml") if "NO_BACKUP" in str(task.get("ansible.builtin.debug"))]
        return self.render(stop["ansible.builtin.debug"]["msg"], "2026-12-07 05:00:00", info, rc)

    # From 02:00:00 to 02:41:07 UTC on 6 December, and from 02:00:00 to 02:06:12 on the 7th.
    TWO = [{"status": {"code": 0}, "backup": [
        {"label": "20261206-020000F", "type": "full", "timestamp": {"start": 1796522400, "stop": 1796524867}},
        {"label": "20261206-020000F_20261207-020000D", "type": "diff", "timestamp": {"start": 1796608800, "stop": 1796609172}}]}]

    def test_is_the_newest_that_had_ended_before_it(self):
        for time, label in {
            "2026-12-06 01:59:59": "",
            "2026-12-06 02:20:00": "",  # while it ran
            "2026-12-06 02:41:07": "",  # as it ended
            "2026-12-06 02:41:08": "20261206-020000F",
            "2026-12-07 02:03:00": "20261206-020000F",  # while the next one ran
            "2026-12-07 02:06:13": "20261206-020000F_20261207-020000D",
        }.items():
            with self.subTest(time):
                self.assertEqual(self.chosen(time, self.TWO), label)

    def test_says_whether_there_is_none_or_the_list_could_not_be_read(self):
        self.assertEqual(self.said(self.TWO), "OP_WORKS_RESTORE_NO_BACKUP")
        self.assertEqual(self.said([{"status": {"code": 2}, "backup": []}]), "OP_WORKS_RESTORE_NO_BACKUP")
        for info, rc in (([{"status": {"code": 99}, "backup": []}], 0), ([], 0), ("ERROR: [039]", 39)):
            with self.subTest(str(info)):
                self.assertEqual(self.said(info, rc), "OP_WORKS_RESTORE_UNLISTED")
                self.assertEqual(self.chosen("2026-12-07 05:00:00", info, rc), "")

    def test_is_given_by_name_and_before_anything_is_made(self):
        play = yaml.safe_load((ANSIBLE / "restore.yml").read_text())[0]
        (restore,) = [task for task in tasks("restore.yml") if "'--type=time'" in str(task.get("ansible.builtin.command"))]
        self.assertIn("['--set=' ~ restore_set, '--type=time'", restore["ansible.builtin.command"]["argv"])
        names = [task["name"] for task in play["tasks"]]
        self.assertEqual(names[:3], ["Check what to restore", "Read pgBackRest's own list of backups", "Stop unless a backup had ended before the time"])


if __name__ == "__main__":
    unittest.main()
