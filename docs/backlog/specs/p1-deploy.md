# P1-DEPLOY: deploy web and worker containers

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.1, NFR-3).

## Context

Same shape as fleet-cmdb ADR 0023 and Shadetree ADR 0023.

## Scope

- Decide where the console VM lives (OQ-4) and define it by hand in Terraform, protected.
- Alerts to email through the existing SES setup.

## Acceptance criteria

- [ ] A merge to `main` touching `console/` deploys both containers, and `/health` reports database, worker heartbeat, newest image age and overdue backups.
- [ ] The worker is not reachable through the tunnel.
