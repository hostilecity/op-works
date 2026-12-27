# LOCAL-TIME: times in the owner's own time zone

Implementation details for the GitHub issue with this key. Requirements: FR-S.6.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

The owner approved it with [its mockups](../../mockups/console/local-time-account.html) on 2026-12-26.

## Why

Every time is in UTC. In New York in winter, "Today" ends at 7pm, a backup "at 02:00" runs at 9pm the evening before, and Sunday's image build starts on Saturday. The audit log's From and To are whole UTC days, which only a tooltip says.

## To do

- Each time becomes a `<time>` element that keeps the exact UTC time (many are plain text today), so a script or a screen reader still has it.
- Each schedule is kept in the zone, not in UTC.

## Decided (owner, 2026-12-26)

- **The zone is each person's.** It is taken from the browser the first time, and is UTC while that can't be read. Your account changes it.
- **A schedule keeps its local time all year.** It is typed and shown in the zone, and its dialog says that it stays at its time when the clocks change.
- **On the night when the clocks skip its hour it runs once, an hour later:** a backup at 02:00 runs at 03:00.

## Approved (owner, 2026-12-27)

- **How the timers keep it, and when a backup counts as missed:** [ADR 0018](../../decisions/0018-database-backups.md)'s amendment. The zone is in the services file. A backup is missed two hours after it was due, or, when its instance was started meanwhile, once that has been up for two hours.
- **A schedule from before stays in UTC.** When it is edited, a choice of UTC or one's own zone is beside its time, with UTC chosen. It isn't in the mockups.
- **A restore's time is typed in one's own zone,** which its form names, or in UTC with "UTC" after it. Its confirmation, result and record name the zone and say the exact UTC time too. It isn't in the mockups.
