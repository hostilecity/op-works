# SERVICE-TABS-POSTGRES: a PostgreSQL tab with health, hygiene, maintenance and its backups

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.2, FR-5.1, FR-5.4, FR-5.5). Decisions: [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0018](../../decisions/0018-database-backups.md). Mockups: [`services-v3-postgres.html`](../../mockups/console/services-v3-postgres.html), [`services-v3-postgres-restore.html`](../../mockups/console/services-v3-postgres-restore.html), [`services-v3-postgres-actions.html`](../../mockups/console/services-v3-postgres-actions.html).

## What it shows, and where it comes from

One read-only run, `postgres_read`, fills the tab. The worker reaches the VM over SSH (Ansible, as for checks) and runs fixed queries with `docker exec postgres psql` as the server's superuser over the local socket, so no password is passed or printed. The result is stored as one JSON row per instance with its time; the tab shows "As of <time>, read by run #n", refreshed hourly and by Refresh (a run, read-only, no confirmation). The hourly reads stay out of Activity while queued, running or once succeeded; failed or cancelled ones are listed (owner, 2026-12-17, FR-1.4, as for the runner tab's reads). Database sizes keep coming from the daily sizes run (FR-5.5).

- **Overview:** `server_version`, postmaster start time, connections (`pg_stat_activity` count, `max_connections`), total size, `data_checksums`. Password auth is shown as a fact: scram-sha-256, set by the postgres role.
- **Databases:** name, size, table count, 90-day growth from the sizes samples, and whether the backup policy covers it.
- **Largest tables** (top 6 across the app's databases): rows estimate (`reltuples`), size with indexes (`pg_total_relation_size`), dead rows % (`n_dead_tup`), last autovacuum and autoanalyze.
- **Hygiene:** tables over 20% dead rows; index bloat estimates (`pgstattuple_approx` if the extension can be created, else the usual catalog estimate, labelled as an estimate); indexes with no scans since the stats reset, over 50 MB; sessions idle in transaction or queries running over 5 min, with pid, application and the statement's text with every literal replaced (`$1`), never values; a newer minor version of the image's tag.

## Backups (moved from the Backups tab)

The Backups card's contents move here unchanged in behaviour (P5-POLICIES, P5-RUNS): state, last and next backup with size and duration, last full, restore window, last restore test, the policy's settings, the repository (Backup bucket integration path) and encryption as one read-only line: "Encrypted (AES-256, pgBackRest)" or "Encrypted (age)". There are no encryption settings (owner, 2026-12-16: no new configs).

- **Edit settings** opens a change of the `backup_agent` inputs, as today.
- **Back up now** (new, `backup_now`): starts the unit of the method in use, once: `op-works-backup-pgbackrest.service` for pgBackRest (a differential), `op-works-backup.service` for pg_dump. Refused while either unit is active (`systemctl is-active`), saying which backup runs. No confirmation: it only adds a backup. The dialog says "Started, see run #n"; there is no progress bar (the unit reports none). When the unit ends the run starts the usual backup check, and the tab's last backup, size and duration come from that check.
- **Check backups now:** today's button (`check_backups`), kept: reads the backup state now instead of at the daily check.
- **Test restore**: today's `restore_test` run, unchanged, with its disk-room refusal shown as an error that says what to free. Its result shows only what the run reports today (`ansible/restore_test.yml` prints each database's table count and the chosen tables' row counts in the restored copy): that it started, the databases and the counted rows. Comparing with live counts or verifying the repository would be new work and is not drawn.
- **Restore** is two steps. Step 1: database, from (a point in time for pgBackRest; the latest dump for pg_dump), and into: a new database beside it (the default, today's restore) or **Replace** it. A point in time without a time, or before the oldest backup had ended, is refused at its field, never restored to the newest backup. The restore itself reads pgBackRest's own list first, takes the newest backup that had ended before the time by its name, and stops before anything is made if there is none. Replace lists what it overwrites (size, tables, last write, changes after the chosen time are lost), that it stops the app's containers, takes a full backup first and the expected downtime. Step 2: type the database's name and a fresh authenticator code (FR-5.4); the button stays off until both are right. Replace is a new `restore` mode; until it is built, step 1 offers only the new database and links the runbook.

## Where actions live

Each action appears once, in the section it belongs to (owner, 2026-12-16), with no Actions card and no Run/Confirm tags: Back up now, Check backups now, Test restore, Restore and Edit settings in Backups; VACUUM ANALYZE, reindex and end session on their Hygiene items (VACUUM's dialog can widen the scope to the whole database); the minor upgrade on the overview's Version tile. Edit settings says what changes and opens a change; the diff is seen only in its pull request.

## Maintenance actions

Each is a worker run with typed parameters, asks to confirm, is audited (`run.started`, `run.finished` with who) and shows its result:

- **VACUUM ANALYZE** a table or a database (`VACUUM (ANALYZE, VERBOSE)`, 2 h timeout).
- **Reindex concurrently** an index or a table (`REINDEX ... CONCURRENTLY`); refused without free disk for one more copy; an invalid leftover is dropped.
- **End session** (`pg_terminate_backend(pid)`), only for a pid the last read listed, re-checked as still idle in transaction.
- **Upgrade minor version** (`postgres_upgrade`): needs role changes, because today nothing pulls a newer `postgres:17`: the compose file uses the floating tag and the postgres role never pulls, and `backup_agent/tasks/pgbackrest.yml` rebuilds its image only when the Dockerfile's hash changes. New role variables, off by default and set only by this run: `postgres_pull: true` (pull the tag, then recreate the container if the image changed) and `backup_agent_rebuild: true` (build with `pull: true` and no cache, then recreate). The run is an Ansible apply outside a change: the services file doesn't change, only the image. That is a new path beside FR-4.2's "applied after merge", for the ADR 0003 amendment. It asks for a fresh authenticator code and warns of the ~30 s outage.

Names are checked against the last read (no free text reaches SQL); identifiers are quoted with `quote_ident`.

## Database sizes (FR-5.5, AC-5.4)

The Backups tab's size chart moves here: the Databases section keeps each database's 90-day sparkline and growth, and shows the main database's daily size over 90 days against the disk (or its volume, once volumes land) as the limit, with the estimate of when it is full and the CSV download. The 30-day alert is unchanged.

## Safety

- The web app holds no credentials; only the worker reaches the VM (ADR 0003).
- No run prints a password, key or query value; specs feed a statement with a literal secret and prove it never reaches the browser, the run log or Activity.
- Destructive steps are only Replace (two steps, second factor) and End session (confirm).

## ADRs to amend (for the owner)

- ADR 0003: new job types `postgres_read`, `postgres_maintenance` (vacuum, reindex, end session), `postgres_upgrade` (an Ansible apply outside a change, with a fresh second factor), `backup_now`, and the `replace` mode of `restore`.
- ADR 0018 and FR-5.1: backups are set on the PostgreSQL tab; Back up now.
- FR-5.5 and AC-5.4: "The Backups tab shows…" becomes "The PostgreSQL tab shows…".

## As built (2026-12-16, for the owner's review)

Choices made while building, the owner being away; each is in the pull request's body too.

- **Back up now's pgBackRest unit** is `op-works-backup-diff.service`: the backup_agent role names its units by type (`op-works-backup-full`/`-diff`), and there is no `op-works-backup-pgbackrest.service`. A refusal says which unit runs and since when, read on the VM, and the console refuses a second Back up now while one is queued or running. The run waits for the unit (an asynchronous `systemctl start`, up to 6 hours) under its own concurrency key, so reads and checks go on beside it as beside the timer's.
- **Index bloat** is always the catalog estimate (ioguide's B-tree estimate), labelled as an estimate: `pgstattuple_approx` measures tables, not indexes, and creating an extension would make the read write. Thresholds: bloat over 30% and 10 MB; dead rows over 20% and at least 1,000 rows; unused indexes over 50 MB that enforce nothing (unique and primary keys are left out).
- **Statements** are redacted on the server, in SQL, by splitting on every literal (quoted, E'', dollar-quoted to the end, numbers) after removing comments, and numbering the places `$1`, `$2`...; the worker redacts again before keeping. A spec runs `ansible/sql/postgres_read_server.sql` against the suite's own database with a session idle in a transaction holding a literal, and proves the literal never leaves the server.
- **The registry's version** comes from `docker buildx imagetools inspect postgres:17` on the VM (its `PG_VERSION`), which pulls nothing. Without buildx or the registry the tile says it couldn't ask. The newer version is also a Hygiene row without an action: the action is the Version tile's.
- **Replace takes the app off its database rather than stopping its containers:** its connection limit set to 0 (after review: rather than `REVOKE CONNECT`, which touches grants) and its sessions ended, so nothing Kamal owns is touched; the copy is restored first, while the app runs, so the downtime is the full backup and the swap. The original is kept as `<database>_before_<time>` rather than overwritten. The overwrite list shows the size and tables at the last read; "last write" isn't shown, as Postgres records no such time.
- **The minor upgrade** runs only while no services change is open and the last Ansible check is in step, so the apply carries only the image. It applies the postgres and backup_agent roles (`--tags postgres,backup_agent`).
- **Restore, step 1** posts to the server for both choices; Replace answers with step 2. The button reads Restore or Next by the choice (CSS only).
- **Restore tests and restores refused for disk room** fail as refused with the play's own message, which says what is free and needed.
- **pgBackRest's backup durations** come from the backup check, which now reads each backup's start; pg_dump's objects carry only their time, so pg_dump shows no duration.
- **The Services tab's Sizes card** shows only on a VM without PostgreSQL; with it, the PostgreSQL tab's Databases section has the chart against the disk, the growth, the "full in" estimate and the CSV. (Since VOLUME-DISKS the Sizes card is gone from the Services tab: disks are on the Disks screen.)
- **After review (PR #306):** Replace refuses while a backup unit runs (before anything and again before the app is cut off), keeps its objects' grants, copies the original's owner, database grants and settings onto the copy, and on failure gives back exactly the CONNECT grants it took; its run's timeout covers the restore, the 6-hour backup and a margin. End session names a session by pid, database and backend start, and every maintenance action needs a read under two hours old. The minor upgrade needs an in-step Ansible check under a day old and newer than the apply of the last services change to the VM's file. The plays pass names to SQL only through psql variables.
- **After the follow-up review (PR #310):** the cut-off is `CONNECTION LIMIT 0`, not `ALLOW_CONNECTIONS false`, because the latter refuses superusers too, and the pg_dump method's full backup connects as the superuser; the grants are never touched, and a failure sets the recorded limit back. The worker passes the play its deadline, and the play refuses before the cut-off when less than 6 h 15 min is left. List settings are split at commas outside double quotes. Object grants by other roles fail a Replace (documented in the runbook). A session in a database whose name the console can't quote shows why End session isn't offered, and a command that ends it by hand only if its pid, backend start and idle-in-transaction state still match. The app's role, owning the database, could lift the limit itself (`ALTER DATABASE ... CONNECTION LIMIT -1`); Kamal's app doesn't, so it only matters to someone at a psql prompt as that role.
