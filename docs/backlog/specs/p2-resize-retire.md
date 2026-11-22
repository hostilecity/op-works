# P2-RESIZE-RETIRE: resize and retire

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.3, AC-2.2, AC-2.3).

## Context

VMs on the old image do not grow their filesystem by themselves; the README's disk-resize runbook still applies to them, and the console says so.

## Scope

- Changes that need power-off are shown in the plan and need a confirmation.
- Retire requires typing the name, retires the host in fleet-cmdb, and keeps backups until their policy expires them.

## Acceptance criteria

- [ ] Growing a disk from 40 to 60 GB ends with about 60 GB inside the guest and no shell session (AC-2.2).
- [ ] A capacity overrun, a disk shrink and a protected retire are each refused with the reason (AC-2.3).
