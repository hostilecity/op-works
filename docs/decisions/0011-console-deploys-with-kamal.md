# ADR 0011: The console deploys with Kamal

- Status: Proposed
- Decision issue: DEC-11
- Requirements: `FR-1.1`, `AC-1.3`, `NFR-3`

## Context

The owner moved Shadetree to Kamal for zero-downtime deploys (Shadetree ADR 0029) and wants the console deployed the same way. Unlike Shadetree, the console has a worker that runs Terraform applies, image builds and restores: stopping it mid-run can leave state locked or half applied. The web and worker split (ADR 0003) also needs the web container to have no provider credentials.

## Decision

- The console deploys with Kamal 2 from `console/config/deploy.yml`, run by GitHub Actions on the self-hosted runner over SSH to the `console` VM. The image is built on a GitHub-hosted runner and pushed to the GitHub Container Registry; the VM pulls it with the run's short-lived token. This is Shadetree's pipeline (its ADR 0029).
- **Roles:** `web` runs behind kamal-proxy (health check `/up`, TLS with the Cloudflare Origin CA certificate for the tunnel, Cloudflare Access in front). `worker` runs the same image with the jobs command, with no proxy and no published port, so the tunnel cannot reach it.
- **Credentials:** provider credentials and the decryption key are secrets of the `worker` role only. The `web` role's environment holds the session secret and database settings. A spec renders both roles' environments and fails if `web` has a provider credential (AC-1.3).
- **Database:** PostgreSQL on the `console` VM joins the Docker network `kamal`, created with a fixed subnet by the Ansible postgres tasks (the same mechanism as for Shadetree, op-works README). `TRUSTED_PROXIES` is that subnet.
- **Runs are never interrupted:** a pre-deploy hook asks `/health` for running applies, builds and restores and stops the deploy if there is one (run it again later). On shutdown the worker stops taking jobs and finishes its current run (`stop_timeout` is set above the longest plan; an apply never gets a kill), so a deploy during a plan waits for it.
- The console never deploys itself or plans its own destruction: the `console` VM is protected (FR-1.2) and the deploy runs from GitHub Actions, not from a console job.

Rejected: the fleet-cmdb style stop-and-swap deploy (a gap in the dashboard during a run, and nothing to protect a running apply); Kamal with a single combined container (the web container would hold the worker's credentials).

## Consequences

- Zero-downtime deploys for the dashboard, and a deploy that waits for or refuses a running apply.
- The runner reaches the `console` VM over SSH and the VM reaches GHCR; the runner VM's limits (OPS-RUNNER-VM) include both.
- The console VM needs memory for two web containers during a deploy (see its size in P1-DEPLOY).
- Issues: P1-APP (Dockerfile, `/up`, `deploy.yml` checked in CI), P1-DEPLOY (the deploy), P4-ROLES (the `kamal` network stays in the postgres role).
