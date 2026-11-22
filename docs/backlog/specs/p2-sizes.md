# P2-SIZES: size catalog and host capacity

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.1).

## Context

OQ-1 must be answered first: the sizes and the host totals.

## Scope

- `InstanceType` model; seed S, M, L only after the owner picks them.
- Capacity counts reserved vCPU, memory and disk of all instances, including stopped ones.

## Acceptance criteria

- [ ] A request over capacity is refused with the numbers, and one over 80% shows a warning.
- [ ] The catalog and host totals are settings changes recorded in the audit log.
