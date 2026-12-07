# P5-SIZES: database and volume sizes over time

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.5, AC-5.4). Mockup: [`instance-backups.html`](../../mockups/console/instance-backups.html).

## Scope

- A daily `size_check` run: over SSH, `pg_database_size` for each database through the postgres container, and `df` for each volume (or the root filesystem, for an instance without volumes). Stored as `SizeSample` (instance, subject, bytes, taken at).
- The Backups tab: the main database's size over 90 days as a line chart with its volume's size as a limit, the 90-day growth, and the estimated date the volume fills at that rate; a table of every database; CSV download of the samples.
- An alert when a volume is expected to fill within 30 days.
