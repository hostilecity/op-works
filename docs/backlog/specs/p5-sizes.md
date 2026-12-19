# P5-SIZES: database and volume sizes over time

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.5, AC-5.4). Mockup: [`instance-backups.html`](../../mockups/console/instance-backups.html).

## Scope

- A daily `size_check` run (`SizeChecksJob`, 05:55 UTC, every created instance): `ansible/sizes.yml` over SSH, read-only, limited to the host. It reads `pg_database_size` for each database through the postgres container (when there is one) and `df` for each real filesystem (volumes and root; tmpfs, overlay and the like left out). The play prints one `OP_WORKS_SIZES` line the worker reads back. Stored as `SizeSample` (instance, kind, subject, bytes, the filesystem's size, taken at).
- The instance's Sizes card: the largest app database's size over 90 days as a line chart, every database and filesystem with its size and 90-day change, when each filesystem fills at that rate (after a week of samples), and a CSV download of the samples. (Since VOLUME-DISKS the card is gone: filesystems are on the Disks screen, with the CSV, and databases on the PostgreSQL tab.)
- An email alert (Alerts::CheckJob) when a filesystem is expected to fill within 30 days, resolved when it no longer is.
