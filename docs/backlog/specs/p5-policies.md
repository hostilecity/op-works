# P5-POLICIES: a database backup policy per instance

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.1). Decision: [ADR 0018](../../decisions/0018-database-backups.md). Mockup: [`instance-backups.html`](../../mockups/console/instance-backups.html).

## Scope

- The policy is the `backup_agent` service's inputs in the instance's services file, not a table of its own (`BackupPolicy` is a form over them): method (`pg_dump`, `pgbackrest`, `none`); for pg_dump an interval (daily, weekly, monthly) and a time; for pgBackRest the time (full on Sundays, differential other days) and the number of full backups kept; the databases (default: the postgres service's, without `*_queue`, `*_cache`, `*_cable`). Only an instance with the postgres service on main has one.
- Applying a policy is a services change (FR-4.2): the file's other services as main has them, `backup_agent`'s inputs replaced (or removed for none), checked by Ansible before approval and applied by it after the merge. No Terraform change.
- pg_dump retention is the bucket's lifecycle rules on `pgdump/daily/`, `weekly/` and `monthly/`, which the runbook has the owner set (the console holds no bucket admin key).
- The mockup's choices of pgBackRest schedule (full monthly, no differentials) and of pg_dump retention aren't built: pgBackRest runs full weekly and differential daily, and retention is the bucket's. Inputs the form doesn't own are kept as main has them, so P5-RUNS can add the restore test's.
- The restore test's schedule and tables to count are P5-RUNS's.
