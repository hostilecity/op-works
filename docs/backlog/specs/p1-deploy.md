# P1-DEPLOY: deploy web and worker containers

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.1, NFR-3).

## Context

Same shape as fleet-cmdb ADR 0023 and Shadetree ADR 0023.

## Scope

- The console runs on a new `console` VM in the platform project (OQ-4, answered 2026-11-25): `tf-config/projects/platform/instance_console.tf`, hand-written, calling `modules/vm` with the current Packer OVA and cloud-init, with the fleet agent opted in. It is protected: the console refuses any plan that destroys it.
- Docker, the app user and its database on that VM come from the existing Ansible tasks until the service catalog exists (Phase 4).
- Alerts to email through the existing SES setup.

## Acceptance criteria

- [ ] A merge to `main` touching `console/` deploys both containers, and `/health` reports database, worker heartbeat, newest image age and overdue backups.
- [ ] The worker is not reachable through the tunnel.
