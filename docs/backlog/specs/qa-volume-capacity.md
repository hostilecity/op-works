# QA-VOLUME-CAPACITY: count volumes in the host's disk total

Implementation details for the GitHub issue with this key. Requirements: FR-2.1, FR-7.1.

From an isolated QA of the console on 2026-12-26, which the owner asked for: main at 515973e6, run on its own with made-up data, in Chromium at 320 to 1400 px. No real host, integration or worker took part.

## What happens today

- `Capacity#usage` adds up `instances.disk_gb` only. `Volume` is never read. With 1,120 GB of system disks and 330 GB of volumes, Overview says 1.1 of 2 TB (56%); it is 1.45 TB (73%).
- `VmRequest#capacity_result` checks the size alone. A request with a **5,000 GB** volume passed every step on a host with 2,000 GB, with no warning, and the change was opened.
- Add volume and Grow volume never ask `Capacity`.
- A tenant's Room card and the Tenants list leave volumes out as well, while an instance's own page counts them.

**Why it matters:** disks are thin, so nothing fails at first. The datastore fills later, and a full one can stop every instance on it.

## To do

- Count each current volume once, at the larger of its declared and recorded size.
- A grow counts what it adds; a volume that is only attached or detached adds nothing.
- Not here: what the datastore really has free, which the console can't read today.
