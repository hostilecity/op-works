# P5-RUNS: backup runs, restore tests and alerts

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.4, AC-5.3).

## Scope

- Runs report through an authenticated endpoint on the worker side or by the worker reading restic snapshots; decide in the PR.
- Prune runs in the worker on a schedule.

## Acceptance criteria

- [ ] Stopping a VM's backup timer raises an overdue alert within one day (AC-5.3).
- [ ] A restore test restores the latest snapshot to scratch space and checks row counts of chosen tables.
