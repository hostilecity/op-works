# ADR 0018: Database backups per instance, by pg_dump or pgBackRest, to one Google Cloud Storage bucket

- Status: Proposed (owner decisions of 2026-12-06)
- Decision issue: DEC-18 (P5-AGENT)
- Requirements: `FR-5.1`, `FR-5.2`, `FR-5.3`, `FR-5.4`, `FR-5.5`, `AC-5.1` to `AC-5.4`, `NFR-2`
- Supersedes: [ADR 0007](0007-backups-with-restic.md)

## Context

ADR 0007 planned restic snapshots of paths, Docker volumes and database dumps, to a local mount and a B2 or S3 bucket. The owner cares only about databases: volumes are kept across rebuilds (ADR 0017), and what matters on them is the database (owner, 2026-12-06). The databases differ in size: most are a few GB, while Shadetree's could reach 90 GB, where a nightly dump takes hours to restore and loses up to a day of data. Every host runs PostgreSQL 17 from the `postgres:17` image through the postgres role.

## Decision

- **A policy per instance, one of two methods** (owner, 2026-12-06):
  - **pg_dump** (`-Fc`) on a schedule of a day, a week or a month, for small databases. Each dump is a self-contained file, encrypted on the VM with `age` to the console's public key, so it restores into any Postgres version and the bucket's lifecycle rules can expire it.
  - **pgBackRest** for large databases, or where a day's loss is too much: full backups on a schedule, differentials between, and WAL archived continuously, so it restores to any point in the kept window. It writes to Google Cloud Storage natively, encrypts its repository, and expires its own backups. Its `archive_command` runs inside the postgres container, so that instance's postgres service uses an image with pgBackRest in it.
- **One target: a Google Cloud Storage bucket the owner creates by hand,** as the "Backup bucket" integration (OQ-2). pg_dump uses a create-only key, so a VM can't read, overwrite or delete any dump. pgBackRest's key can delete under `pgbackrest/`, which `expire` needs; one key serves every pgBackRest instance, and soft delete on the bucket covers a misuse of it. Each instance's repository passphrase is derived from the console's `age` identity, so the owner keeps one secret offline, not one per instance. The worker holds a read key for restores and restore tests.
- **No local copy, and no restic.** restic's deduplication buys little on compressed dumps that change every night, and its pruning needs a prune key and conflicts with lifecycle rules. pgBackRest has its own incremental backups.
- **Restores are safe by default:** into a new database beside the original; replacing it takes a fresh second factor and backs up the current database first.
- **Sizes are watched:** the worker samples database sizes and volume usage daily (FR-5.5), so growth that calls for pgBackRest, or a bigger volume, shows before it bites.

Rejected:
- **pg_basebackup alone:** a physical copy with no upload, retention, encryption or WAL handling; pgBackRest does all of that.
- **restic for everything** (ADR 0007): see above.
- **Backing up volumes as files:** the files of a running database aren't a consistent copy, and nothing else on volumes needs backing up (owner, 2026-12-06).

## Consequences

- 3-2-1 is no longer the shape: one offsite copy, plus the live database. The bucket's soft delete and the create-only key are what protect it.
- The `age` private key and pgBackRest passphrases must also be kept offline by the owner, or a lost console means unrestorable backups.
- pgBackRest backups restore only to the same major version; a Postgres upgrade takes a dump or `pg_upgrade` and a new full backup.
