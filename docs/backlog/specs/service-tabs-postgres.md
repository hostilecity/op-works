# SERVICE-TABS-POSTGRES: a PostgreSQL tab with health, hygiene, maintenance and its backups

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.2, FR-5.1, FR-5.4, FR-5.5). Decisions: [ADR 0003](../../decisions/0003-web-and-worker-split.md), [ADR 0018](../../decisions/0018-database-backups.md). Mockups: [`services-v3-postgres.html`](../../mockups/console/services-v3-postgres.html), [`services-v3-postgres-restore.html`](../../mockups/console/services-v3-postgres-restore.html), [`services-v3-postgres-actions.html`](../../mockups/console/services-v3-postgres-actions.html).

## What it shows, and where it comes from

One read-only run, `postgres_read`, fills the tab. The worker reaches the VM over SSH (Ansible, as for checks) and runs fixed queries with `docker exec postgres psql` as the server's superuser over the local socket, so no password is passed or printed. The result is stored as one JSON row per instance with its time; the tab shows "As of <time>, read by run #n", refreshed hourly and by Refresh (a run, read-only, no confirmation). Database sizes keep coming from the daily sizes run (FR-5.5).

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
- **Restore** is two steps. Step 1: database, from (a point in time for pgBackRest; the latest dump for pg_dump), and into: a new database beside it (the default, today's restore) or **Replace** it. Replace lists what it overwrites (size, tables, last write, changes after the chosen time are lost), that it stops the app's containers, takes a full backup first and the expected downtime. Step 2: type the database's name and a fresh authenticator code (FR-5.4); the button stays off until both are right. Replace is a new `restore` mode; until it is built, step 1 offers only the new database and links the runbook.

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
