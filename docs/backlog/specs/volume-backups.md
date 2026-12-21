# VOLUME-BACKUPS: scope backups of persistent volumes

Implementation details for the GitHub issue with this key. Requirements: FR-7.1, FR-7.2. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md). A scoping issue: it records the open questions and decides nothing.

## Goal

Persistent volumes hold data that outlives their instance: a database's files, Docker's data root, uploads, anything a service writes under `/srv`. Today only PostgreSQL's data is backed up (ADR 0018), and a rebuild's backup step runs only for that (owner, 2026-12-21). The owner wants backups of persistent volumes scoped, not only PostgreSQL's.

## Open questions

- **Method.** What is backed up: the volume's disk file, its filesystem, or each service's own data? With what tool, and does a service stop or quiesce for it?
- **Target.** Where the backups go: the Backup bucket (ADR 0018), the datastore, or somewhere else; and how they are encrypted and how long they are kept.
- **Schedule.** Whether each volume has its own schedule, one per instance, or one taken only on demand; and how a backup is checked afterwards.
- **Restore.** What a restore looks like: a whole volume, a folder in it, onto the same instance or another; and how one is tested.
- **Rebuild gate.** Whether a volume's backup gates a rebuild as PostgreSQL's does, and how it combines with PostgreSQL's when an instance has both.
