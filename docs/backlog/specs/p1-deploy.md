# P1-DEPLOY: deploy web and worker containers

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.1, NFR-3).

## Context

[ADR 0011](../../decisions/0011-console-deploys-with-kamal.md): Kamal, as in Shadetree (its ADR 0029; op-works PR "Shadetree VMs: kamal network"). The pipeline is Shadetree's: a hosted job builds the image and pushes it to GHCR, the self-hosted runner runs `kamal deploy --skip-push` over SSH.

## Scope

- The console runs on a new `console` VM in the platform project (OQ-4, answered 2026-11-25): `tf-config/projects/platform/instance_console.tf`, hand-written, calling `modules/vm` with the current Packer OVA and cloud-init, with the fleet agent opted in. It is protected: the console refuses any plan that destroys it.
- Docker, the app user and its database on that VM come from the existing Ansible tasks until the service catalog exists (Phase 4). Add a `console` group to `ansible/hosts` and a `group_vars/console.yml` with `postgres_kamal_network: kamal` and a fixed `postgres_kamal_subnet` (a /24 not used by Shadetree's hosts), as `group_vars/shadetree.yml` does; the tasks create the network and join PostgreSQL to it. `TRUSTED_PROXIES` is that subnet.
- `console/config/deploy.yml` (from P1-APP): roles `web` (kamal-proxy, `app_port` 3000, health check `/up`, the Origin CA certificate as a Kamal secret, `forward_headers`) and `worker` (`cmd: bin/jobs`, no proxy, no ports). Provider credentials and the decryption key are `servers.worker.env.secret` only; `web` gets the session secret and database settings. Container hardening flags as Shadetree's (`cap-drop ALL`, `no-new-privileges`, read-only with tmpfs); the worker also gets what Terraform, Packer, Ansible and restic need to write (a data volume for plugin caches and run workspaces).
- `.github/workflows/deploy.yml`: hosted build and push, then the self-hosted job (SSH config, certificate check, `kamal deploy --skip-push`, `kamal registry logout`), copied in shape from Shadetree's; secrets only on the steps that need them.
- **Runs are never interrupted.** `.kamal/hooks/pre-deploy` calls `/health` for running applies, image builds and restores and exits non-zero if any (the workflow says to re-run). The worker traps TERM, stops taking jobs, and finishes the current run; `stop_timeout` is above the longest plan, and an apply is never killed by a deploy.
- The `console` VM needs memory for two web containers while a deploy overlaps (Shadetree's staging VM is 2 GB; size this one when its instance file is written).
- A spec (`spec/deploy/config_spec.rb`) renders the `web` and `worker` environments from `deploy.yml` and fails if `web` has any key on the credential list (AC-1.3).
- Rollback is a re-run of an earlier deploy (its image is in GHCR). Migrations run before traffic moves and must stay backward-compatible with the previous release.
- Alerts to email through the existing SES setup.

## Acceptance criteria

- [ ] A merge to `main` touching `console/` deploys both roles with no dropped dashboard request, and `/health` reports database, worker heartbeat, newest image age and overdue backups.
- [ ] The worker has no proxy and is not reachable through the tunnel, and the web role's rendered environment holds no provider credential.
- [ ] A deploy is refused while a run is applying, and a worker stopped by a deploy finishes its current run first.
