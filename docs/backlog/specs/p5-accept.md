# P5-ACCEPT: Phase 5 acceptance and delivery note

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (AC-5.1, AC-5.2, AC-5.3, AC-5.4, NFR-2).

## Context

Final gate.

## Scope

- Run each criterion, including a restore of the console itself.

## Acceptance criteria

- [ ] AC-5.1 to AC-5.4 each have recorded evidence in the delivery note.
- [ ] The console's own database restores from its offsite copy onto a scratch VM.

## Where it stands (2026-12-23)

From main and its merged pull requests. What only the console's pages can show isn't claimed here.

**Done**
- Built: policies, agents, the bucket, checks, restores, restore tests, alerts and sizes (#157, #158, #160).
- shadetree is on pgBackRest since 2026-12-11 (#191). It is the only instance with a backup on main.
- Its restore test failed on 2026-12-22. #400 fixed what was inferred to be the cause. The owner says a test restore has worked since (told in chat, 2026-12-23; the run's own date isn't noted here).

**Left**

| What | Who | How long |
|---|---|---|
| **First: turn on pg_dump for the console's own instance.** Its database has no backup today, and the rows below need one | Owner | 10 minutes, then a night |
| AC-5.1: on shadetree, **Restore** into a new database from ten minutes ago. Drop the copy after | Owner | 30 minutes |
| AC-5.1: the console's dump is in the bucket after its time, and its own **Test restore** passes | Owner | 10 minutes |
| AC-5.2: the Backup bucket's **Test** says the writer is refused reading and deleting. It is the key every pg_dump instance gets | Owner | 2 minutes |
| AC-5.3: stop a backup timer (`systemctl stop op-works-backup.timer`), wait for the next daily check and its email, start it again | Owner | A day |
| AC-5.4: sizes are read since #157 (2026-12-07), so 90 days of them can't show before March 2027. Accept it on the days there are, or keep it open | Owner | A decision |
| The console's database restored onto a scratch VM: the rehearsal in #174 | Owner, with an agent's runbook | About two hours |
| Write `docs/delivery/phase-5.md`, which doesn't exist yet, with the date of shadetree's passed restore test from its PostgreSQL tab | Agent | After the owner's part |
