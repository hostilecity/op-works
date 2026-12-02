# P4-ROLES: service catalog from today's task files

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.1, FR-4.3, AC-4.1).

## Context

[ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md). Screen: [Services](../../mockups/console/services.html).

## Scope

- Move `ansible/tasks/*.yml` into `ansible/roles/<name>/` with `meta/console.yml`.
- Turn `group_vars/shadetree_*.yml` into instance inputs; keep a generated inventory for break-glass runs.
- The postgres role keeps the optional **Kamal network** input (`postgres_kamal_network`, `postgres_kamal_subnet`, today in `group_vars/shadetree.yml`; the console VM uses it too, ADR 0011): create the network with the fixed subnet, stop on a different existing one, and join the container to it. The input is a closed schema, a name and a /24.

## Acceptance criteria

- [ ] Running the new roles against the existing hosts in `--check` mode shows no changes.
- [ ] Installing PostgreSQL on a new VM produces the same databases (including `_cable`) and user as today's `shadetree_staging` setup (AC-4.1).
- [ ] With the Kamal network input set, the `kamal` network has the given subnet and the postgres container is on it.
