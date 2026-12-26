"""roles/backup_agent's timers in a time zone (LOCAL-TIME, FR-5.1): their OnCalendar lines, the timers and the script as
Ansible writes them, and the zone in a services file. What systemd makes of the lines is real_backup_timers.py's."""
import sys
import unittest
from pathlib import Path

import yaml
from ansible.parsing.dataloader import DataLoader
from ansible.plugins.loader import filter_loader, init_plugin_loader
from ansible.template import Templar, trust_as_template

ROOT = Path(__file__).resolve().parent.parent
ROLE = ROOT / "roles/backup_agent"
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "filter_plugins"))
init_plugin_loader()
filter_loader.add_directory(str(ROOT / "filter_plugins"))
import backup_schedule  # noqa: E402
import inventory  # noqa: E402

NEW_YORK = "America/New_York"


def written(template, **values):
    """A template as the role writes it, with its defaults."""
    variables = yaml.safe_load((ROLE / "defaults/main.yml").read_text()) | {"instance_name": "db-1", "backup_agent_at": "02:00"} | values
    text = trust_as_template((ROLE / "templates" / template).read_text())
    return Templar(loader=DataLoader(), variables=variables).template(text)


def calendar(unit):
    return [line.removeprefix("OnCalendar=") for line in unit.splitlines() if line.startswith("OnCalendar=")]


class BackupScheduleTest(unittest.TestCase):
    def test_a_night_the_clocks_skip_gets_its_own_line_an_hour_later(self):
        lines = backup_schedule.on_calendar("02:00", "daily", NEW_YORK)
        self.assertEqual(lines[0], "*-*-* 02:00:00 America/New_York")
        self.assertIn("2027-03-14 07:00:00 UTC", lines)  # 03:00 in New York
        self.assertEqual(len(lines), 26)  # one a year
        self.assertIn("2027-03-14 07:30:00 UTC", backup_schedule.on_calendar("02:30", "weekly", NEW_YORK))

    def test_only_a_run_that_is_due_and_skipped_gets_one(self):
        self.assertEqual(backup_schedule.on_calendar("03:00", "daily", NEW_YORK), ["*-*-* 03:00:00 America/New_York"])
        self.assertEqual(backup_schedule.on_calendar("02:00", "diff", NEW_YORK), ["Mon..Sat *-*-* 02:00:00 America/New_York"])  # always a Sunday
        self.assertEqual(backup_schedule.on_calendar("02:00", "monthly", NEW_YORK), ["*-*-01 02:00:00 America/New_York"])

    def test_a_schedule_without_a_zone_keeps_its_timer_and_script_as_they_were(self):
        daily = written("op-works-backup.timer.j2", backup_agent_interval="daily")
        self.assertEqual(calendar(daily), ["*-*-* 02:00:00 UTC"])
        self.assertIn("daily at 02:00 UTC.", daily)
        for kind, days in (("full", "Sun"), ("diff", "Mon..Sat")):
            self.assertEqual(calendar(written("op-works-backup-pgbackrest.timer.j2", item={"type": kind})), [f"{days} *-*-* 02:00:00 UTC"])
        self.assertIn("day=$((10#$(date -u +%d)))\n", written("op-works-backup-pg-dump.sh.j2"))

    def test_a_schedule_in_a_zone(self):
        full = written("op-works-backup-pgbackrest.timer.j2", item={"type": "full"}, backup_agent_zone=NEW_YORK)
        self.assertEqual(calendar(full), backup_schedule.on_calendar("02:00", "full", NEW_YORK))
        self.assertIn("at 02:00 America/New_York.", full)
        weekly = written("op-works-backup.timer.j2", backup_agent_interval="weekly", backup_agent_zone=NEW_YORK)
        self.assertEqual(calendar(weekly), backup_schedule.on_calendar("02:00", "weekly", NEW_YORK))
        # The month's first run is by the zone's day, as the timer's is.
        self.assertIn("day=$((10#$(TZ=America/New_York date +%d)))\n", written("op-works-backup-pg-dump.sh.j2", backup_agent_zone=NEW_YORK))

    def test_the_inventory_takes_a_zone_of_the_time_zone_data_only(self):
        entries = {"backup_agent": yaml.safe_load((ROLE / "meta/console.yml").read_text()) | {"depends_on": []}}
        given = {"method": "pgbackrest", "databases": ["shop"], "at": "02:00"}
        found, _ = inventory.host_vars("f", {"backup_agent": given | {"zone": NEW_YORK}}, entries)
        self.assertEqual(found["backup_agent_zone"], NEW_YORK)
        self.assertNotIn("backup_agent_zone", inventory.host_vars("f", {"backup_agent": given}, entries)[0])
        for zone in ("New York", "../etc/passwd", "America/Nowhere", 5, ""):
            with self.assertRaisesRegex(inventory.Refused, "zone isn't a valid time_zone"):
                inventory.host_vars("f", {"backup_agent": given | {"zone": zone}}, entries)


if __name__ == "__main__":
    unittest.main()
