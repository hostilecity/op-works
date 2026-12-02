# P1-DEPLOY: deploy web and worker containers

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.1, NFR-3).

## Context

[ADR 0011](../../decisions/0011-console-deploys-with-kamal.md): Kamal, as in Shadetree (its ADR 0029; op-works #63). The pipeline is Shadetree's: a hosted job builds the image and pushes it to GHCR, the self-hosted runner runs `kamal deploy --skip-push` over SSH.

## Scope

- The console runs on a new `console` VM in the platform project (OQ-4, answered 2026-11-25): `tf-config/projects/platform/instance_console.tf`, hand-written, calling `modules/vm` with the current Packer OVA and cloud-init, with the fleet agent opted in. It is protected: the console refuses any plan that destroys it.
- Docker, the app user and its database on that VM come from the existing Ansible tasks until the service catalog exists (Phase 4). Add a `console` group to `ansible/hosts`, add `console` to `hosts:` in `ansible/playbook.yml`, and add `group_vars/console.yml` with the database user, password lookup and databases (`console_production`, `_cache`, `_queue`, `_cable`) plus `postgres_kamal_network: kamal` and a fixed `postgres_kamal_subnet`, as `group_vars/shadetree.yml` does (op-works #63). `TRUSTED_PROXIES` is that subnet plus `lb`'s LAN address (the tunnel connector, which kamal-proxy sees as the client), never all private ranges (`console/lib/trusted_proxies.rb`). Networks are per host, so the subnet may repeat Shadetree's.
- `console/config/deploy.yml` (from P1-APP): roles `web` (kamal-proxy, `app_port` 3000, health check `/up`, the Origin CA certificate as a Kamal secret, `forward_headers`) and `worker` (`cmd: exec bin/jobs`, no proxy, no ports). Provider credentials and the decryption key are `servers.worker.env.secret` only; `web` gets the session secret and database settings. Kamal applies root-level `volumes`, `options` and `stop_timeout` to every role, so the worker's data volume (plugin caches, run workspaces) and its long `stop_timeout` go under `servers.worker`, and the hardening flags (`cap-drop ALL`, `no-new-privileges`, read-only with tmpfs, as Shadetree's) are repeated on each role. Deploy settings live in `console/.kamal/secrets`, a file of its own (not Shadetree's `secrets-common`).
- `.github/workflows/deploy.yml`: hosted build and push, then the self-hosted job (SSH config, certificate check, `kamal deploy --skip-push`, `kamal registry logout`), copied in shape from Shadetree's; secrets only on the steps that need them.
- **Runs are not interrupted by a deploy.** Kamal boots the new worker before it stops the old one, so the two overlap while the old one drains. To keep that safe:
  - `console/.kamal/hooks/pre-deploy` calls `POST /deploy/pause` on the origin (`https://<ORIGIN_HOST>`, with a bearer deploy token that is a GitHub environment secret and a `web` Kamal secret; not through Access). The console answers 409 while any apply, image build or restore is running, and the hook fails (re-run the deploy later). Otherwise it sets a pause flag: no new run starts, queued ones wait.
  - `console/.kamal/hooks/post-deploy` and a failed deploy (the workflow's cleanup) call `POST /deploy/resume`; the new worker also clears a flag older than an hour. `GET /deploy/status` shows it.
  - The old worker finishes its current run on TERM: `bin/jobs` runs as PID 1 through `exec`, and `SolidQueue.shutdown_timeout` is at least `servers.worker.stop_timeout`. That timeout is a bound, not a guarantee (Docker kills at its end): set it above the longest apply, image build or restore, which the pause flag makes rare to hit.
- The `console` VM needs memory for two web containers while a deploy overlaps (Shadetree's staging VM is 2 GB; size this one when its instance file is written).
- AC-1.3's spec is P1-INTEGRATIONS's. It reads the rendered environments of both roles from `console/config/deploy.yml` (`kamal config`), and this issue keeps it passing: `web` may only have keys on an allowlist (session secret, database settings, deploy token, proxy settings), so a new key fails until reviewed.
- Rollback is a re-run of an earlier deploy (its image is in GHCR). Migrations run before traffic moves and must stay backward-compatible with the previous release.
- Alerts to email through the existing SES setup.

## Acceptance criteria

- [ ] A merge to `main` touching `console/` deploys both roles with no dropped dashboard request, and `/health` reports database, worker heartbeat, newest image age and overdue backups.
- [ ] The worker has no proxy and is not reachable through the tunnel, and the web role's rendered environment holds no provider credential.
- [ ] A deploy is refused while a run is applying (the pre-deploy hook gets a 409 from `/deploy/pause`), no new run starts during a deploy, and a worker stopped by a deploy finishes its current run first.
