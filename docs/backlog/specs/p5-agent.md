# P5-AGENT: backup agents and the backup bucket integration

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.2, FR-5.3, AC-5.2). Decision: [ADR 0018](../../decisions/0018-database-backups.md).

## Scope

- **Integration** "Backup bucket": the bucket name; a create-only service-account key (Storage Object Creator) for pg_dump; a key for pgBackRest (Object Admin, IAM-conditioned on `pgbackrest/`); a read key (Object Viewer) for the worker. Sealed to the worker. Its check writes an object with the create-only key and proves that key can't read or delete it, then lists the bucket with the read key, and confirms soft delete and uniform access are on.
- **Role `backup_agent`**, method `pg_dump`: a systemd timer runs `pg_dump -Fc` for each chosen database in a throwaway `postgres:<major>` container, pipes it through `age -r <console public key>`, and uploads it to `pgdump/<instance>/<database>/<period>/<time>.dump.age` with the create-only key. Reports the result to the console.
- **Role `backup_agent`**, method `pgbackrest`: the postgres role's image gains pgBackRest (`images/` or a small Dockerfile in the role, pinned); `archive_mode = on`, `archive_command = pgbackrest archive-push %p`; repository `gcs` at `pgbackrest/<instance>/`, `repo1-cipher-type=aes-256-cbc` with a passphrase per instance; timers for `backup --type=full` and `--type=diff`; `expire` by `repo1-retention-full`.
- **Keys offline.** The integration page shows how to export the `age` private key and the passphrases for the owner's password manager.
