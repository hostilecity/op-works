"""The backup timers' lines read by the systemd of each distribution an instance can have (LOCAL-TIME): the timer of each
kind runs once every night it is due, at its time in its zone, an hour later on the night when the clocks skip it, and
once on the night when they repeat it. In containers thrown away after: real_backup_timers.py debian:13 ubuntu:26.04; or
with this machine's own systemd: real_backup_timers.py local."""
import re
import subprocess
import sys
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "filter_plugins"))
import backup_schedule  # noqa: E402

FIRST, NIGHTS = date(2027, 1, 1), 730
SCHEDULES = [("02:00", "America/New_York"), ("02:30", "America/New_York"), ("01:30", "America/New_York"), ("01:30", "Europe/London"), ("00:00", "America/Santiago"),
             ("02:15", "Australia/Lord_Howe"), ("03:00", "Africa/Casablanca"), ("02:00", "Asia/Tokyo"), ("02:00", "UTC")]
TIMES = re.compile(r"(?:Next elapse|Iter(?:\.|ation) #\d+): \w{3} (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) UTC")


def runs(image, lines):
    """The times in UTC at which a timer with these OnCalendar lines runs: at each line's, and once where two agree."""
    calendar = ["env", "TZ=UTC", "systemd-analyze", "calendar", f"--iterations={NIGHTS + 10}", f"--base-time={FIRST - timedelta(days=1)} 00:00:00 UTC", *lines]
    said = subprocess.run(calendar if image == "local" else ["docker", "exec", image, *calendar], check=True, capture_output=True, text=True).stdout
    return sorted({datetime.fromisoformat(when).replace(tzinfo=timezone.utc) for when in TIMES.findall(said)})


def expected(at, every, zone):
    """Once each night it is due: the first of a time that comes twice, and as much later as the clocks skip."""
    days = [FIRST + timedelta(days=n) for n in range(NIGHTS)]
    return [datetime.fromisoformat(f"{day} {at}").replace(tzinfo=ZoneInfo(zone)).astimezone(timezone.utc) for day in days if backup_schedule.DUE[every](day)]


def check(image):
    for at, zone in SCHEDULES:
        for every in backup_schedule.DAYS:
            info, last = ZoneInfo(zone), FIRST + timedelta(days=NIGHTS)
            found = [when for when in runs(image, backup_schedule.on_calendar(at, every, zone)) if FIRST <= when.astimezone(info).date() < last]
            wrong = set(found) ^ set(expected(at, every, zone))
            if wrong:
                sys.exit(f"{every} at {at} {zone}: {', '.join(sorted(map(str, wrong)))} UTC")
    print(f"{len(SCHEDULES) * len(backup_schedule.DAYS)} timers run once each night they are due")


for image in sys.argv[1:]:
    print(f"== {image}", flush=True)
    if image == "local":
        check(image)
        continue
    name = subprocess.run(["docker", "run", "--detach", "--rm", f"mirror.gcr.io/library/{image}", "sleep", "3600"], check=True, capture_output=True, text=True).stdout.strip()
    try:
        subprocess.run(["docker", "exec", name, "sh", "-c", "apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends systemd tzdata > /dev/null && systemctl --version | head -1"], check=True)
        check(name)
    finally:
        subprocess.run(["docker", "rm", "--force", name], check=True, capture_output=True)
