# P4-ROLES: service catalog from today's task files

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.3, AC-4.1).

## Context

[ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). Screen: [Services](../../mockups/console/services.html).

## Scope

- Move `ansible/tasks/*.yml` into `ansible/roles/<name>/` with `meta/console.yml`.
- Turn `group_vars/shadetree_*.yml` into instance inputs; keep a generated inventory for break-glass runs.

## Acceptance criteria

- [ ] Running the new roles against the existing hosts in `--check` mode shows no changes.
- [ ] Installing PostgreSQL on a new VM produces the same databases and user as today's `shadetree_staging` setup (AC-4.1).
