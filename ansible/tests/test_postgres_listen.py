"""PostgreSQL for apps on other instances (POSTGRES-LISTEN): the lines that say who may connect, and the port, which is there only with
the setting. real_postgres_move.py's part "size and waiting" does it for real."""
import os
import re
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml
from ansible.template import trust_as_template

from tests.test_volume_roles import ROOT, flat, passes, role_vars, slurped, task, templar

SCRIPT = (ROOT / "roles/postgres/files/opw-postgres-hba.py").read_text()
# As the image makes it: initdb's, and the entrypoint's last line.
IMAGES = """# "local" is for Unix domain socket connections only
local   all             all                                     trust
# IPv4 local connections:
host    all             all             127.0.0.1/32            trust
# IPv6 local connections:
host    all             all             ::1/128                 trust
local   replication     all                                     trust
host    replication     all             127.0.0.1/32            trust
host    replication     all             ::1/128                 trust

host all all all scram-sha-256
"""
OURS = """# op-works: other instances may connect, the superuser may not.
host all postgres all reject
host replication postgres all reject
# op-works: end
"""
OPENED = IMAGES.replace("host all all all scram", OURS + "host all all all scram")


class WhoMayConnectTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.file = Path(self.dir.name) / "pg_hba.conf"

    def run_(self, step, text=None, *flags):
        if text is not None:
            self.file.write_text(text)
        done = subprocess.run(["python3", "-I", "-c", SCRIPT, step, self.dir.name, "postgres", *flags], capture_output=True, text=True, check=False)
        return done.stdout.strip() if done.returncode == 0 else done.stderr.strip()

    def test_the_superuser_is_refused_before_the_images_line_lets_everyone_in_with_a_password(self):
        self.file.write_text(IMAGES)
        self.file.chmod(0o600)
        was = self.file.stat()
        self.assertEqual((self.run_("open", None, "--check"), self.file.read_text()), ("changed", IMAGES))
        self.assertEqual((self.run_("open"), self.file.read_text()), ("changed", OPENED))
        now = self.file.stat()
        self.assertEqual((stat.S_IMODE(now.st_mode), now.st_uid, now.st_gid), (0o600, was.st_uid, was.st_gid))
        self.assertEqual((self.run_("open"), self.run_("open", None, "--check")), ("same", "same"))

    def test_closed_again_it_is_the_images_file_and_one_never_opened_is_left_alone(self):
        self.assertEqual((self.run_("close", OPENED), self.file.read_text()), ("changed", IMAGES))
        self.assertEqual((self.run_("close"), self.file.read_text()), ("same", IMAGES))
        for text in (b"host all all all trust\n", b"include other.conf\n", b"# caf\xe9\nhost all all all md5"):  # not this one's to judge
            self.file.write_bytes(text)
            self.assertEqual((self.run_("close"), self.file.read_bytes()), ("same", text))

    def test_nothing_is_opened_over_a_line_that_lets_in_from_outside_any_other_way(self):
        for line, why in [("host all all 10.0.0.0/8 trust", "lets in from outside with trust"), ("host app app 10.0.0.0/8 md5", "with md5"), ("hostssl all all all password", "with password"),
                          ("host all all 10.0.0.0 255.0.0.0 trust", "with trust"), ("host all all samenet trust", "with trust"), ("host \"a b\", c all 0.0.0.0/0 trust", "with trust"),
                          ("host all all 0.0.0.0/0 trust # scram-sha-256", "with trust"), ("host all all fe80::1%eth0/64 trust", "with trust"), ("host all \"#x\" 0.0.0.0/0 trust", "with trust"),
                          ("include /etc/other.conf", "can't be read here"), ("host all all \\", "can't be read here"), ("host all all all", "can't be read here")]:
            with self.subTest(line):
                text = IMAGES.replace("host all all all", f"{line}\nhost all all all")
                self.assertIn(why, self.run_("open", text))
                self.assertEqual(self.file.read_text(), text)
        self.assertIn("no line of it lets anyone in", self.run_("open", IMAGES.replace("host all all all scram-sha-256\n", "")))

    def test_its_lines_go_before_an_owners_own_too(self):
        text = IMAGES.replace("host all all all", "host app app 10.0.0.0/8 scram-sha-256\nhost all all all")
        self.run_("open", text)
        self.assertEqual(self.file.read_text(), text.replace("host app app", OURS + "host app app"))
        # And back to the front when something was put before them.
        moved = "host all all 10.9.0.0/16 scram-sha-256\n"
        self.assertEqual(self.run_("open", moved + OPENED), "changed")
        self.assertEqual(self.file.read_text(), OURS + moved + IMAGES)
        self.assertIn("changed by hand", self.run_("open", OPENED.replace("host replication postgres all reject\n", "")))

    def test_the_file_as_it_was_is_kept_until_postgresql_has_read_the_new_one(self):
        self.file.write_text(IMAGES)
        self.file.chmod(0o600)
        self.assertEqual((self.run_("undo"), self.file.read_text()), ("same", IMAGES))
        self.run_("open", None, "--check")
        self.assertEqual(os.listdir(self.dir.name), ["pg_hba.conf"])
        self.run_("open")
        self.assertEqual(self.run_("open"), "same")  # after a run that was cut off there: the same one is still kept
        self.assertEqual((self.run_("undo"), self.file.read_text(), stat.S_IMODE(self.file.stat().st_mode)), ("undone", IMAGES, 0o600))
        self.run_("open")
        self.assertEqual((self.run_("done"), self.run_("done"), self.run_("undo")), ("done", "done", "same"))
        self.assertEqual((self.file.read_text(), os.listdir(self.dir.name)), (OPENED, ["pg_hba.conf"]))

    # The second review of #740.
    def test_an_edit_made_since_is_never_undone_and_closing_leaves_nothing_behind(self):
        self.run_("open", IMAGES)
        edited = OPENED + "host app app 10.0.0.0/8 scram-sha-256\n"  # after a run that was cut off here
        self.file.write_text(edited)
        self.assertEqual((self.run_("undo"), self.file.read_text(), os.listdir(self.dir.name)), ("left", edited, ["pg_hba.conf"]))
        kept = Path(self.dir.name) / ".pg_hba.conf.op-works-before"
        kept.write_text("include other.conf\n")
        self.assertEqual((self.run_("undo"), self.file.read_text()), ("left", edited))
        for text, said in ((OPENED, "changed"), (IMAGES, "same")):
            kept.write_text(IMAGES)
            self.assertEqual((self.run_("close", text, "--check"), kept.exists()), (said, True))
            self.assertEqual((self.run_("close"), self.file.read_text(), os.listdir(self.dir.name)), (said, IMAGES, ["pg_hba.conf"]))

    def test_a_new_clusters_is_for_later_and_no_link_is_followed(self):
        self.assertEqual(self.run_("open"), "later")
        elsewhere = Path(self.dir.name) / "elsewhere"
        elsewhere.write_text(IMAGES)
        self.file.symlink_to(elsewhere)
        self.assertIn("pg_hba.conf:", self.run_("open"))
        self.assertEqual((self.run_("close"), elsewhere.read_text()), ("same", IMAGES))


class RoleTest(unittest.TestCase):
    def compose(self, **inputs):
        text = (ROOT / "roles/postgres/templates/postgres-compose.yml.j2").read_text()
        return templar("postgres", **inputs).template(trust_as_template(text))

    def test_the_port_is_published_only_with_the_setting_and_nothing_else_changes(self):
        for network in ({}, {"postgres_kamal_network": "kamal"}):
            alone, opened = self.compose(**network), self.compose(postgres_used_by="other_instances", **network)
            self.assertNotIn("5432", alone)
            self.assertEqual(opened.replace('    ports:\n      - "0.0.0.0:5432:5432"\n', ""), alone)
            self.assertEqual(yaml.safe_load(opened)["services"]["postgres"]["ports"], ["0.0.0.0:5432:5432"])
        self.assertEqual(self.compose(postgres_used_by="other_instances", postgres_port_held=True), self.compose())
        self.assertNotIn("ports", (ROOT / "roles/backup_agent/templates/postgres.pgbackrest.yml.j2").read_text())

    def test_only_the_apps_own_user_and_never_the_superuser(self):
        name = "Check who uses it"
        self.assertTrue(passes("postgres", name, postgres_used_by="other_instances", postgres_app_user="app"))
        self.assertFalse(passes("postgres", name, postgres_used_by="other_instances", postgres_app_user="postgres"))
        self.assertFalse(passes("postgres", name, postgres_used_by="everyone", postgres_app_user="app"))

    def test_something_else_on_its_port_stops_it_but_its_own_doesnt(self):
        name = "Stop if something else has PostgreSQL's port"
        self.assertTrue(passes("postgres", name, postgres_port_taken={"rc": 1}, postgres_deployed_compose={"failed": True}))
        self.assertFalse(passes("postgres", name, postgres_port_taken={"rc": 0}, postgres_deployed_compose={"failed": True}))
        self.assertFalse(passes("postgres", name, postgres_port_taken={"rc": 0}, postgres_deployed_compose=slurped(self.compose())))
        self.assertTrue(passes("postgres", name, postgres_port_taken={"rc": 0}, postgres_deployed_compose=slurped(self.compose(postgres_used_by="other_instances"))))
        pattern = task("postgres", "Look for something else on PostgreSQL's port")["ansible.builtin.command"]["argv"][2]
        for line, found in [("   0: 0100007F:1538 00000000:0000 0A 00000000:00000000", True), ("  12: 00000000000000000000000000000000:1538 00000000000000000000000000000000:0000 0A 0", True),
                            ("   1: 0100007F:1538 0200007F:A1B2 01 00000000:00000000", False), ("   2: 0100007F:1539 00000000:0000 0A 00000000:00000000", False)]:
            self.assertEqual(bool(re.search(pattern, line)), found, line)

    def test_what_it_runs_and_when(self):
        self.assertEqual(templar("postgres", postgres_hba_step="open", ansible_check_mode=False).template(trust_as_template(role_vars("postgres")["postgres_hba"]))[4:], ["open", "/opt/postgres/data/pgdata", "postgres"])
        self.assertEqual(templar("postgres", postgres_hba_step="open", ansible_check_mode=True).template(trust_as_template(role_vars("postgres")["postgres_hba"]))[-1], "--check")
        names = [one.get("name") for one in flat(yaml.safe_load((ROOT / "roles/postgres/tasks/main.yml").read_text()))]
        order = ["Stop if something else has PostgreSQL's port", "Create host data directory", "Settle who may connect before its port is published", "Create compose file", "Stack deploy", "Wait for postgres to be ready",
                 "Take the lines for other instances out again", "Look for the app user"]
        self.assertEqual([name for name in names if name in order], order)

    # The review of #740: a new cluster had its port before the lines, and one over a line PostgreSQL can't read was left down.
    def test_postgresql_runs_without_its_port_and_has_read_the_lines_before_the_port_is_published(self):
        steps = list(flat(yaml.safe_load((ROOT / "roles/postgres/tasks/open.yml").read_text())))
        names = [one["name"] for one in steps]
        order = ["Deploy it without the port", "Wait for PostgreSQL to take connections", "Let only the app's user in from other instances", "Ask PostgreSQL for lines it can't read", "Put the file back as it was",
                 "Stop if PostgreSQL can't read who may connect", "Have PostgreSQL read who may connect", "Ask PostgreSQL again once it has read them", "Forget the file as it was"]
        self.assertEqual([name for name in names if name in order], order)
        stop = next(one for one in steps if one["name"] == order[5])["ansible.builtin.assert"]
        for said, passed in (("\n", True), ("line 7: unrecognized authentication option name: \"foo\"\n", False)):
            templating = templar("postgres", postgres_hba_unread={"stdout": said})
            self.assertEqual(all(templating.evaluate_conditional(trust_as_template(c)) for c in stop["that"]), passed)
        self.assertIn('(line 7: unrecognized authentication option name: "foo"), and wouldn\'t start again with it.', templating.template(trust_as_template(stop["fail_msg"])))
        for before, runs in (({"exists": False}, False), ({"exists": True, "container": {"State": {"Running": True}}}, True), ({"exists": True, "container": {"State": {"Running": False}}}, False), ({"skipped": True}, False)):
            self.assertEqual(templar("postgres", postgres_before=before).evaluate_conditional(trust_as_template("postgres_runs_before")), runs)


if __name__ == "__main__":
    unittest.main()
