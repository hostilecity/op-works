"""The restored server of restore.yml and restore_test.yml (P5-RUNS): with hot_standby on, PostgreSQL stops recovery when
max_connections is lower than the original's ("recovery aborted because of insufficient parameter settings"), which
stopped shadetree's restore test (2026-12-22)."""

import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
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


if __name__ == "__main__":
    unittest.main()
