"""When the backup timers run (LOCAL-TIME, FR-5.1; owner, 2026-12-26): at the policy's time in its zone all year, and
once, an hour later, on the night when the clocks skip it. systemd takes a zone in OnCalendar and runs once in an hour
that comes twice, but on the night the hour is skipped it doesn't run at all, nor that week for a weekly timer. So each
of those nights gets a line of its own, in UTC. The console works out the next run the same way (BackupSchedule). Used by
roles/backup_agent and tested by tests/test_backup_schedule.py."""
from datetime import date, datetime, timedelta, timezone
from zoneinfo import ZoneInfo

UTC = "UTC"
DAYS = {"daily": "*-*-*", "weekly": "Sun *-*-*", "monthly": "*-*-01", "full": "Sun *-*-*", "diff": "Mon..Sat *-*-*"}
DUE = {"daily": lambda day: True, "weekly": lambda day: day.weekday() == 6, "monthly": lambda day: day.day == 1,
       "full": lambda day: day.weekday() == 6, "diff": lambda day: day.weekday() != 6}
# The nights written down: fixed years, so a timer's file changes only when its schedule or its zone's rules do.
FIRST, LAST = date(2026, 1, 1), date(2050, 12, 31)


def skipped(at, zone, due):
    """The times in UTC of the runs due on nights when zone's clocks skip at."""
    hour, minute = map(int, at.split(":"))
    info, day, found = ZoneInfo(zone), FIRST, []
    while day <= LAST:
        local = datetime(day.year, day.month, day.day, hour, minute, tzinfo=info)
        there = local.astimezone(timezone.utc)
        # Only a time that doesn't exist comes back as another one: as much later as the clocks went forward.
        if due(day) and there.astimezone(info).replace(tzinfo=None) != local.replace(tzinfo=None):
            found.append(there)
        day += timedelta(days=1)
    return found


def on_calendar(at, every, zone=UTC):
    """The timer's OnCalendar values, for every: daily, weekly or monthly, or pgBackRest's full or diff."""
    lines = [f"{DAYS[every]} {at}:00 {zone}"]
    return lines if zone == UTC else lines + [f"{when:%Y-%m-%d %H:%M}:00 UTC" for when in skipped(at, zone, DUE[every])]


class FilterModule:
    def filters(self):
        return {"backup_on_calendar": on_calendar}
