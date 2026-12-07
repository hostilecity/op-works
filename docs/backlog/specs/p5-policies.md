# P5-POLICIES: a database backup policy per instance

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.1). Decision: [ADR 0018](../../decisions/0018-database-backups.md). Mockup: [`instance-backups.html`](../../mockups/console/instance-backups.html).

## Scope

- `BackupPolicy` belongs to an instance that has the postgres service: method (`pg_dump`, `pgbackrest`, `none`); for pg_dump an interval (day, week, month), a time and a retention; for pgBackRest the full and differential schedules and the number of full backups kept; the databases (default: the app's, without `*_queue`, `*_cache`, `*_cable`); the restore test's schedule and tables to count.
- Applying a policy writes it into the instance's services file as the `backup_agent` service's inputs and runs `service_apply` (FR-4.2). No Terraform change.
- pg_dump retention maps to bucket lifecycle rules on `pgdump/` by period, which the integration page lists for the owner to set (the console holds no bucket admin key).
