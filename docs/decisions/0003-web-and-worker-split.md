# ADR 0003: Web and worker split; catalog-only jobs

- Status: Proposed; amended by [ADR 0023](0023-tenants-own-roots-cross-state-moves.md) (2026-12-13): job parameters name a tenant or root, not a project; a move runs inside `apply`; one new job type, `abandon`, for a half-imported move (approved by the owner, 2026-12-13)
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

## Amendment proposed: the GitHub runner's job types (SERVICE-TABS-RUNNER, 2026-12-17; for the owner's approval)

Two job types for a VM's GitHub runner tab, each taking a tenant and an instance name and nothing else, both Ansible limited to that host (as `size_check` and `backup_check`):

- `runner_read`: read-only. `ansible/runner_read.yml` reads the runner's service state, whether a job runs (its `Runner.Worker` process), the runner's own "Running job" lines, its registration, version and work folder; then the GitHub integration's token reads the repository's workflow runs and their jobs (Actions: Read-only, which the integration already needs; no Administration permission). Every 5 minutes for each VM with the runner, and from the tab's Refresh.
- `runner_restart`: confirmed on the tab. `ansible/runner_restart.yml` waits up to 30 minutes for the current job to end, then restarts the runner's service, checking for a job again in the same command, so it doesn't cut a job it can see (one the runner accepts in that instant could still be). A job still running fails the run with nothing restarted. It reads no file in the runner's folder: the service is the one actions.runner.* unit systemd has.
