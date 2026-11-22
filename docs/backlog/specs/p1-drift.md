# P1-DRIFT: drift between git, state and vSphere

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.2, AC-1.2).

## Context

Drift is the console's main read-only value in Phase 1.

## Scope

- Scheduled refresh (default hourly) and on demand.
- Drift shown on the instance and counted on the overview.

## Acceptance criteria

- [ ] Changing a VM's memory in vSphere by hand shows it drifted within one refresh (AC-1.2).
- [ ] A refresh never changes anything (it runs `terraform plan -refresh-only` or reads vSphere directly).
