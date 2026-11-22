# P4-INSTALL: install, check and drift

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.2, AC-4.2, AC-4.3).

## Context

[ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md)

## Scope

- Form generated from the catalog entry's input schema.
- `service_apply` runs `ansible-playbook --limit <host> --tags <service>` after merge; `service_check` runs with `--check --diff` on a schedule.

## Acceptance criteria

- [ ] A Check run on a host changed by hand shows it drifted and changes nothing (AC-4.2).
- [ ] A secret input never appears in git, the run log or the browser after saving (AC-4.3).
