"""roles/package_lists (FR-4.2): an instance reads its package lists once, before any service is installed or checked."""
import os
import re
import subprocess
import tempfile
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

    def test_it_reads_them_only_where_a_suite_was_never_read_and_in_a_check_too(self):
        find, read, stop = yaml.safe_load((ROOT / "roles/package_lists/tasks/main.yml").read_text())
        self.assertEqual((find["check_mode"], find["changed_when"]), (False, False))
        self.assertEqual((read["when"], read["check_mode"], read["changed_when"], read["failed_when"]), ("package_lists_unread.stdout | length > 0", False, False, False))
        self.assertEqual(read["ansible.builtin.command"]["argv"], ["apt-get", "update", "-q", "-o", "APT::Update::Error-Mode=any"])
        self.assertIn("package_lists_read.rc != 0", stop["when"])

    def test_of_an_address_only_the_host_is_shown(self):
        names = yaml.safe_load((ROOT / "roles/package_lists/tasks/main.yml").read_text())[2]["vars"]
        for said, shown in {
            "Failed to fetch http://deb.debian.org/debian trixie Release  404  Not Found": "Failed to fetch http://deb.debian.org/... trixie Release  404  Not Found",
            "E: The repository 'https://me:p@ss@apt.example.org/t0ken/debian trixie Release' does": "E: The repository 'https://apt.example.org/... trixie Release' does",
            "https://apt.example.org?key=t0ken x\nhttps://apt.example.org:8443/a?key=t0ken": "https://apt.example.org/... x\nhttps://apt.example.org:8443/...",
        }.items():
            self.assertEqual(re.sub(names["package_lists_address"], names["package_lists_shown"], said), shown)

    def unread(self, targets, *there, lists=True):
        """What the look finds unread, of apt's targets ([URI, suite, its component's path, its entry]), with these Release files there.
        lists: whether apt has any list."""
        script = yaml.safe_load((ROOT / "roles/package_lists/tasks/main.yml").read_text())[0]["ansible.builtin.shell"]["cmd"]
        with tempfile.TemporaryDirectory() as folder:
            had, lists = lists, Path(folder)
            for name in there:
                (lists / name).touch()
            lines = "".join(f"{uri} {lists}/{uri.split('://')[1].replace('/', '_')}dists_{suite}_{key.replace('/', '_')} {key} {entry}\n" for uri, suite, key, entry in targets)
            (lists / "targets").write_text(lines)
            (lists / "apt-get").write_text(f"#!/bin/sh\ncase \"$*\" in *--no-release-info*) cat {lists}/targets ;; *) echo '{'one' if had else ''}' ;; esac\n")
            (lists / "apt-get").chmod(0o755)
            done = subprocess.run(["bash", "-c", script], env={**os.environ, "PATH": f"{folder}:{os.environ['PATH']}"}, capture_output=True, text=True, check=True)
        return done.stdout.splitlines()

    def test_a_suite_counts_as_read_by_its_release_file(self):
        main, security = "http://deb.debian.org/debian/", "http://security.debian.org/debian-security/"
        own = "/etc/apt/sources.list:1"
        targets = [(main, "trixie", "main/binary-amd64/Packages", own), (main, "trixie", "main/binary-all/Packages", own),
                   (security, "trixie-security", "main/binary-amd64/Packages", "/etc/apt/sources.list.d/debian.sources:2")]
        read = "deb.debian.org_debian_dists_trixie_InRelease"
        self.assertEqual(self.unread(targets), [main, security])
        self.assertEqual(self.unread(targets, read), [security])  # half read
        self.assertEqual(self.unread(targets, read, "security.debian.org_debian-security_dists_trixie-security_Release"), [])
        # Its lists alone don't make it read; a disc and another repository don't count.
        self.assertEqual(self.unread(targets[:1], "deb.debian.org_debian_dists_trixie_main_binary-amd64_Packages"), [main])
        self.assertEqual(self.unread([("cdrom://disc/", "trixie", "main/binary-amd64/Packages", own),
                                      ("https://download.docker.com/linux/debian/", "trixie", "stable/binary-amd64/Packages", "/etc/apt/sources.list.d/docker.sources:1")]), [])
        # Debian's cloud images: read once, when there is no list at all.
        cloud = [("mirror+file:///etc/apt/mirrors/debian.list/", "trixie", "main/binary-amd64/Packages", "/etc/apt/sources.list.d/debian.sources:1")]
        self.assertEqual((self.unread(cloud, lists=False), self.unread(cloud)), (["no list at all"], []))


if __name__ == "__main__":
    unittest.main()
