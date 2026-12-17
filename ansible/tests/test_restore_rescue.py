"""restore.yml's Replace rescue (SERVICE-TABS-POSTGRES): it sets the original's connection limit back only from a limit the
noting task read, never from a failed or empty read, which would set it to 0 and cut the app off."""
import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.template import Templar, trust_as_template

PLAY = Path(__file__).resolve().parent.parent / "restore.yml"


def rescue_task(name):
    for task in yaml.safe_load(PLAY.read_text())[0]["tasks"]:
        for step in task.get("rescue", []):
            if step.get("name") == name:
                return step
    raise AssertionError(f"no rescue task {name!r} in restore.yml")


class ReplaceRescueTest(unittest.TestCase):
    def runs(self, registered):
        variables = {} if registered is None else {"restore_connlimit": registered}
        when = rescue_task("Give the original its connections back")["when"]
        return Templar(loader=DataLoader(), variables=variables).evaluate_conditional(trust_as_template(when))

    def test_sets_back_only_a_limit_that_was_read(self):
        self.assertTrue(self.runs({"failed": False, "changed": False, "rc": 0, "stdout": "40"}))
        self.assertTrue(self.runs({"failed": False, "changed": False, "rc": 0, "stdout": "-1\n"}))
        self.assertFalse(self.runs({"failed": False, "changed": False, "rc": 0, "stdout": ""}))
        self.assertFalse(self.runs({"failed": False, "changed": False, "rc": 0, "stdout": "40\nx"}))
        self.assertFalse(self.runs({"failed": True, "changed": False, "rc": 1, "stdout": "", "msg": "psql failed"}))
        self.assertFalse(self.runs({"failed": False, "changed": False, "skipped": True}))


if __name__ == "__main__":
    unittest.main()
