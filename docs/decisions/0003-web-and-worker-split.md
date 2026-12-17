# ADR 0003: Web and worker split; catalog-only jobs

- Status: Proposed; amended by [ADR 0023](0023-tenants-own-roots-cross-state-moves.md) (2026-12-13): job parameters name a tenant or root, not a project; a move runs inside `apply`; one new job type, `abandon`, for a half-imported move (approved by the owner, 2026-12-13); amended by SERVICE-TABS-POSTGRES (2026-12-16, below, for the owner's approval): the job types `postgres_read`, `postgres_maintenance`, `postgres_upgrade` and `backup_now`, the `replace` mode of `restore`, and an Ansible apply outside a change for a minor upgrade; amended by FLEET-AGENT-SERVICE (2026-12-17, below, for the owner's approval): `fleet_preregister` retired, and the fleet-cmdb credential opened by the Ansible runs that install the agent; **amendment proposed by CLOUDFLARE-TUNNEL-SERVICE (2026-12-17; proposed, for the owner's approval): the job type `tunnel_read`, and Account › Cloudflare Tunnel › Edit on the Cloudflare integration's token** (below)
- Decision issue: DEC-03
- Requirements: `FR-S.1`, `FR-S.5`, `FR-1.1`, `AC-1.3`, `NFR-1`

## Context

The console holds the keys to vSphere, Cloudflare, the state bucket, GitHub, the backups and every VM over SSH. It is the most valuable target in the homelab. The part that faces the browser should not hold those keys.

## Decision

- Web and worker run as two containers from one image. The web container has no provider credentials in its environment and cannot decrypt stored ones; only the worker can.
- The worker runs a fixed set of job types (`plan`, `propose`, `apply`, `image_build`, `service_check`, `service_apply`, `backup_apply`, `restore_test`, `integration_check`, `fleet_preregister`, `fleet_retire`) with server-validated, typed parameters. `integration_check` was added by P1-INTEGRATIONS: an integration's connection test must open its credential, which only the worker can do. Its one parameter names a provider from a closed list. `fleet_preregister` and `fleet_retire` were added by [ADR 0015](0015-console-uses-fleet-cmdb-operator-api.md): they open the fleet-cmdb integration's service credential, and take a project and a change request of the matching kind. No job type takes a command line, script, path or free text that reaches a shell.
- The worker is reachable from nothing; it pulls jobs from the database queue.

Rejected: one container for both (a web compromise would expose every credential); running Terraform in GitHub Actions on the self-hosted runner (the runner would need the same credentials, and the console would lose live logs and approval control).

## Consequences

- Credentials are encrypted with a key the web container does not have; the web container stores ciphertext it cannot read. P1-INTEGRATIONS does this with sealed boxes: the web container holds only an X25519 public key, so it can seal a credential an operator saves, and only the worker's private key opens one.
- A spec checks that the web container's configuration contains no provider credential (AC-1.3).
- Adding a job type is a code change with review, never a setting.

## Amendment: the PostgreSQL tab's job types (SERVICE-TABS-POSTGRES, 2026-12-16; for the owner's approval)

The PostgreSQL tab (mockups `docs/mockups/console/services-v3-postgres*.html`, approved in PR #285) reads the server and acts on it. Each action is a worker run in Activity with who started it; the web app still holds no credential, and the worker reaches the VM over SSH with Ansible as for checks. New job types, each with typed parameters only (the console names only what its last read listed; the plays check each name as an identifier again and pass it to SQL only through psql variables, as an identifier with `format('%I')` or as a literal with `:'name'`, never written into the SQL text):

- **`postgres_read`** (tenant, instance): `ansible/postgres_read.yml`, read-only. `psql` runs inside the container as the server's superuser over its local socket, so no password is passed or printed. A session's statement leaves the server with every literal replaced by `$n` (`ansible/sql/postgres_read_server.sql`), and the worker replaces any left again before keeping it. Hourly, and from the tab's Refresh, without confirmation.
- **`postgres_maintenance`** (tenant, instance, action `vacuum`, `reindex` or `terminate`, database, and a schema, table, index, or a session's pid and backend start), only from a read under two hours old: `VACUUM (ANALYZE, VERBOSE)` of a table or a database within 2 hours; `REINDEX ... CONCURRENTLY` of an index or a table's indexes, refused without free disk for one more copy, an invalid copy dropped if it fails; `pg_terminate_backend` of a session the last read listed, matched by pid, database and backend start together (so never a later session given the same pid), only while it is still idle in a transaction. Each is confirmed in its dialog.
- **`postgres_upgrade`** (tenant, instance), with a fresh second factor (purpose `upgrade_postgres`): **an Ansible apply outside a change**, a path beside FR-4.2's "applied after merge". It applies the `postgres` and `backup_agent` roles from main with two role variables only it sets, `postgres_pull` and `backup_agent_rebuild` (each role's `defaults/main.yml`, off by default), which pull `postgres:17` again and rebuild the pgBackRest image on it without the cache, so the container is recreated on the tag's newer minor version. The services file doesn't change, only the image. It runs only while the VM's services are applied as main has them: no services change open, and the last Ansible check in step, under a day old and newer than the apply of the last services change to the VM's file, so the apply carries nothing else.
- **`backup_now`** (tenant, instance): starts the method's backup unit once (`op-works-backup.service` for pg_dump, `op-works-backup-diff.service` for pgBackRest), refused while any backup unit runs, waits for it, then starts a `backup_check`. No confirmation: it only adds a backup.
- **`restore`, mode `replace`** (a new optional parameter; `new` stays the default), with the database's name typed and a fresh second factor (purpose `replace_database`): the copy is made beside the original while the app runs, keeping its objects' grants, and given the original's owner, connection limit, database grants and settings; refused while any backup unit runs, or when the run's deadline no longer leaves time for the backup; then the original's connection limit goes to 0 (every role but superusers refused; its grants untouched) and its sessions end, a full backup of the method in use is taken, and in one transaction the original is renamed `<database>_before_<time>` (kept, refusing connections) and the copy takes its name. A failure before the swap sets the connection limit back and keeps the copy. Its run may take the restore's 5 hours, the backup's 6 and a margin; the worker tells the play its deadline, and the play cuts the app off only when the backup and the swap still fit before it, so the worker never stops it part-way with the app cut off.

The runs table's `job_type` check lists the four new types (migration `20261217010000_add_postgres_tab`).

## Amendment proposed: the GitHub runner's job types (SERVICE-TABS-RUNNER, 2026-12-17; for the owner's approval)

Two job types for a VM's GitHub runner tab, each taking a tenant and an instance name and nothing else, both Ansible limited to that host (as `size_check` and `backup_check`):

- `runner_read`: read-only. `ansible/runner_read.yml` reads the runner's service state, whether a job runs (its `Runner.Worker` process), the runner's own "Running job" lines, its registration, version and work folder; then the GitHub integration's token reads the repository's workflow runs and their jobs (Actions: Read-only, which the integration already needs; no Administration permission). Every 5 minutes for each VM with the runner, and from the tab's Refresh.
- `runner_restart`: confirmed on the tab. `ansible/runner_restart.yml` waits up to 30 minutes for the current job to end, then restarts the runner's service, checking for a job again in the same command, so it doesn't cut a job it can see (one the runner accepts in that instant could still be). A job still running fails the run with nothing restarted. It reads no file in the runner's folder: the service is the one actions.runner.* unit systemd has.

## Amendment: the fleet agent's job types (FLEET-AGENT-SERVICE, 2026-12-17; for the owner's approval)

No job type is added. `fleet_preregister` is no longer started (ADR 0015 as amended): its runs stay in history, and the runs table's check still lists it. `service_apply`, `service_install` and `service_check` also open the fleet-cmdb integration's service credential on the worker when it is set up: the first two to get the agent's one-time token when main's services file lists it, all three to read the host's liveness. `fleet_retire` takes an applied retire, or an applied services change that removed the fleet agent, and nothing else.

## Amendment proposed: the Cloudflare Tunnel's read and the token's scope (CLOUDFLARE-TUNNEL-SERVICE, 2026-12-17; proposed, for the owner's approval)

The owner decided on 2026-12-17 that the Cloudflare Tunnel app's Cloudflare-side resources, the tunnel and each route's DNS record, are Terraform in the VM's tenant root, generated by the console and changed through the normal change flow ("TF is the pattern we are building on"; spec `docs/backlog/specs/cloudflare-tunnel-service.md`, mockups `docs/mockups/console/services-v3-tunnel*.html`). The worker makes no Cloudflare API call of its own for them, and the web app still holds no provider credential.

- **The token.** The roots' existing Cloudflare credential, the Cloudflare integration's token the worker passes as `TF_VAR_cloudflare_api_token` (ADR 0012), keeps Zone › Zone › Read and Zone › DNS › Edit on its zones and gains **Account › Cloudflare Tunnel › Edit** on the one account, so Terraform can create and destroy tunnels. The integration's check proves it. The change's plan run also uses it, read-only, to look a new route's hostname up before planning.
- **One job type,** `tunnel_read` (tenant, instance): read-only, over SSH, cloudflared's metrics on `127.0.0.1` and the unit's journal, redacted on the worker and kept off `run_log_lines`. Every 5 minutes and from Refresh. A route's DNS state comes from the root's plans, not from this read.
- **The tunnel credential** is a sensitive output of the root: the worker reads it for each Ansible run that needs it and passes it in the environment, as it does other secrets for plays. It is in the root's state, which is never committed or logged.
