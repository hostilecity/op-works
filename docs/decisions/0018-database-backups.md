# ADR 0018: Database backups per instance, by pg_dump or pgBackRest, to one Google Cloud Storage bucket

- Status: Proposed (owner decisions of 2026-12-06); amended by SERVICE-TABS-POSTGRES (2026-12-16, below, for the owner's approval): backups are set and run on the PostgreSQL tab, Back up now, and Replace from the console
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

## Amendment: backups on the PostgreSQL tab (SERVICE-TABS-POSTGRES, 2026-12-16; for the owner's approval)

- **Where:** a policy is set, and its backups checked, tested and restored, on the instance's PostgreSQL tab, in its Backups section; there is no Backups tab (SERVICES-MARKETPLACE removed it, and its address lands on the PostgreSQL tab). Edit settings opens the same services change of the `backup_agent` inputs as before; its diff is seen only in the pull request. Encryption is shown as a read-only fact, "Encrypted (AES-256, pgBackRest)" or "Encrypted (age)": there are no encryption settings (owner, 2026-12-16).
- **Back up now** (`backup_now`, ADR 0003's amendment): one backup outside the schedule, by the method's own unit, so its keys and scripts are the timer's: a pg_dump of every database the policy names, or a pgBackRest differential. Refused while any backup unit runs. The unit reports no progress; the run waits for it to end and starts the usual backup check, from which the tab's last backup, size and duration come.
- **Durations:** the backup check also reads when each of pgBackRest's last backups began, so the tab shows how long each took. pg_dump's objects carry only their time.
- **Replace** (FR-5.4): from the console, in two steps, with the database's name typed and a fresh second factor. Refused while any backup unit runs, before anything is made and again before the app is cut off, and before the cut-off when the run's deadline no longer leaves 6 hours and a margin for the backup and the swap. The copy is restored beside the original first, while the app runs, with its objects' grants (no `--no-privileges`), and given the original's owner, connection limit, database grants and settings (`ALTER DATABASE ... SET`, `ALTER ROLE ... IN DATABASE ... SET`, each value quoted as a literal, a list setting element by element); then the original's connection limit goes to 0 and its sessions are ended (every role but superusers is refused, so the pg_dump backup still connects; its grants are never touched, where `REVOKE` could fail on dependent grants or lose grant options, and `ALLOW_CONNECTIONS false` would refuse the backup too; the app's role, owning the database, could lift the limit with `ALTER DATABASE ... CONNECTION LIMIT -1`, which a Kamal-deployed app never does), which takes the app off its database without touching its containers (Kamal owns them); a full backup of the method in use is taken; and the original is renamed `<database>_before_<time>`, kept refusing connections until the owner drops it, as the copy takes its name. A failure before the swap sets the connection limit back. What a replace doesn't carry: every object belongs to the app's user (restored with `--no-owner` as it), and comments and security labels on the database itself are not copied. Object grants are restored as the app's user, so a grant made by another role (a non-owner grantor, or on an extension's member objects) fails the restore: nothing is replaced, and the runbook says what to do. The runbook's manual replace stays for a replace stopped part-way.

## Amendment: a renamed instance keeps its folder (INSTANCE-RENAME; owner, 2026-12-22)

- **An instance's backups stay in the folder of its first name** when it is renamed: `pgdump/<period>/<folder>/` and `/pgbackrest/<folder>`. The services file says the folder (`backup_agent`'s `folder`), written by the rename and never typed. Without it, the folder is the instance's name.
- **pgBackRest's passphrase is derived from the folder's name,** so the repository stays readable and no new full backup is needed.
- **No other instance takes that name while its backups go there:** a new one's would go to the same folder.
- Turning the backups off and on again starts a new folder, under the name the instance has then.

## Amendment: a schedule in a time zone (LOCAL-TIME; owner, 2026-12-26)

The owner decided that a schedule keeps its local time all year, and that on the night when the clocks skip its hour it runs once, an hour later. How that is done is design, which he approved on 2026-12-27:

- **The services file holds the zone** (`backup_agent`'s `zone`, an IANA name). Without one the time is in UTC, so a schedule from before keeps its timer as it was, until its dialog's choice of UTC or one's own zone is changed (approved with it).
- **The timer names the zone, and each night it would miss has a line of its own.** systemd runs a time that comes twice once, at the first, but skips a night that hasn't that time, and with it a weekly timer's week. The role writes those nights in UTC, to 2050, from the zone's rules. CI has the systemd of Debian 13 and Ubuntu 26.04 read them.
- **The month's first pg_dump,** which also goes to `monthly/`, is by the day in the schedule's zone.
- **A backup is overdue once the last run that was due has had two hours,** and the newest backup is from before it, unless that run still goes on. The limits by age stay beside it (26 hours for a daily one, an hour more in a zone, for the night when the clocks go back). Backups are checked at 06:10 UTC as before, and also after each run, but not in the two hours after the console started the instance, whose missed backup may only then be on its way. Where the services changed since that run, only the limits by age count until the next one.
- **A restore's time is typed in one's own zone,** or in UTC with UTC after it, and is that one moment from then on (approved with it). A time that the clocks skip or repeat is refused.
- **Known:** on the night when the clocks go back, a backup can run twice, an hour apart, when its time comes twice and its timer started after that hour began again: one due in its last five minutes, by the random delay, or one started late. Nothing is lost.
