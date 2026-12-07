# P5-RUNS: backup runs, restores, restore tests and alerts

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.4, AC-5.1, AC-5.3). Decision: [ADR 0018](../../decisions/0018-database-backups.md).

## Scope

- **Reports.** Each backup posts its time, size and result to the console; pgBackRest's also the last archived WAL and the restorable window (`pgbackrest info`).
- **Restore tests** (`restore_test` run): the worker restores the latest backup into a scratch `postgres:<major>` container (pgBackRest: `restore --type=immediate` into a scratch data directory) and counts rows of the policy's tables.
- **Restores** (`restore` run): into a new database beside the original by default; pgBackRest to a chosen time. Replacing the original takes a fresh second factor, backs up the current database first, and stops the app's services around it.
- **Alerts.** An overdue backup, WAL archiving behind by more than an hour, or a failed restore test shows on the overview and the instance page.
