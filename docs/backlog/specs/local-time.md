# LOCAL-TIME: times in the owner's own time zone

Implementation details for the GitHub issue with this key. Requirements: FR-S.6.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

**A proposal.** The owner asked for ideas; he hasn't decided on this one. New screens get mockups first, which he approves.

## Why

Every time is in UTC. In New York in winter, "Today" ends at 7pm, a backup "at 02:00" runs at 9pm the evening before, and Sunday's image build starts on Saturday. The audit log's From and To are whole UTC days, which only a tooltip says.

## To do

- Each time becomes a `<time>` element that keeps the exact UTC time (many are plain text today), so a script or a screen reader still has it.
- Decide per schedule whether it is kept in UTC, and so moves by an hour twice a year, or in the zone.

## Questions for the owner

Proposed, not decided, until he approves [the mockups](../../mockups/console/local-time-account.html):

- The zone is each person's. It is taken from the browser the first time, and Your account changes it.
- A schedule is typed and shown in that zone, and its dialog says that it stays at its time when the clocks change.

Open, with what [the mockups](../../mockups/console/local-time-account.html), which are for review, draw:

- Is a schedule kept in UTC or in the zone? Drawn: in the zone, so a backup at 02:00 stays at 02:00 all year.
- What if the browser's zone can't be read the first time? Recommended: UTC until one is chosen. Not drawn.
- When does a backup at 02:00 run on the night when the clocks skip that hour? Recommended: once, at 03:00. Not drawn.
