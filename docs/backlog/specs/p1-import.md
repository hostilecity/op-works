# P1-IMPORT: import the six existing VMs as instances

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.2, AC-1.1).

## Context

[ADR 0004](../../decisions/0004-generated-terraform-and-vm-module.md). Screen: [Instances](../../mockups/console/instances.html).

## Scope

- Generate `tf-config/instances/<name>.tf` for security, fleet, shadetree, stg-shadetree, loadbalancer (sandbox moved in P0) with `moved` blocks; delete the copied blocks and their `dns.tf` records.
- Answer OQ-5 (actual OS on each VM) and record it on the instance.
- A `plan` run type refreshes observed state.

## Acceptance criteria

- [ ] Each move is a pull request whose `terraform plan` shows no changes (AC-1.1).
- [ ] The Instances page lists all six with observed state from vSphere, and protected instances are marked.
