"""roles/package_lists (FR-4.2): an instance reads its package lists once, before any service is installed or checked."""
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent


class PackageListsTest(unittest.TestCase):
    def setUp(self):
        self.plays = yaml.safe_load((ROOT / "playbook.yml").read_text())
        self.play = next(play for play in self.plays if play["name"] == "Package lists")

    def test_it_comes_before_every_service_whatever_the_tags(self):
        services = [play for play in self.plays if play.get("roles") and play is not self.play]
        self.assertTrue(all(self.plays.index(self.play) < self.plays.index(play) for play in services))
        self.assertEqual(self.play["roles"], [{"role": "package_lists", "tags": "always"}])
        # Every host with a service, and no other: a host in no play is how the worker knows that nothing is left to do.
        self.assertEqual(set(self.play["hosts"].split(":")), {play["hosts"] for play in services})

    def test_it_reads_them_only_where_there_are_none_and_in_a_check_too(self):
        find, read = yaml.safe_load((ROOT / "roles/package_lists/tasks/main.yml").read_text())
        self.assertEqual(find["register"], "package_lists_found")
        self.assertEqual((read["when"], read["check_mode"], read["changed_when"]), ("package_lists_found.matched == 0", False, False))
        self.assertEqual(read["ansible.builtin.apt"], {"update_cache": True})


if __name__ == "__main__":
    unittest.main()
