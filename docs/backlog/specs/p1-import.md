# P1-IMPORT: import the six existing VMs as instances

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.2, AC-1.1).

## Context

[ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md). Screen: [Instances](../../mockups/console/instances.html).

## Scope

- In each project's root (after [P0-STATE-SPLIT](p0-state-split.md)), generate `instance_<name>.tf` for security (homealert), fleet (fleet), shadetree and stg-shadetree (shadetree), lb (platform; DNS name `lb`), with `moved` blocks (sandbox moved in P0); delete the copied blocks and their `dns.tf` records.
- Answer OQ-5 (actual OS on each VM) and record it on the instance.
- A `plan` run type refreshes observed state.

## Acceptance criteria

- [ ] Each move is a pull request whose `terraform plan` shows no changes (AC-1.1).
- [ ] The Instances page lists all six with observed state from vSphere, and protected instances are marked.
