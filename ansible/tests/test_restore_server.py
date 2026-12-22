"""The restored server of restore.yml and restore_test.yml (P5-RUNS): with hot_standby on, PostgreSQL stops recovery when
max_connections is lower than the original's ("recovery aborted because of insufficient parameter settings"), which
stopped shadetree's restore test (2026-12-22)."""

import unittest
from pathlib import Path

import yaml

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


if __name__ == "__main__":
    unittest.main()
