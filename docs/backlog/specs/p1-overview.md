# P1-OVERVIEW: overview and activity pages

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-1.4, FR-S.6).

## Context

Screens: [Overview](../../mockups/console/overview.html).

## Scope

- Empty states for images and backups until Phases 3 and 5.

## Acceptance criteria

- [ ] Both pages match the approved mockups and work at phone width.
- [ ] Activity is filterable by type, instance and state, and each row opens the run's log.

## Notes from implementation

- **Overview**, for the project in the picker or every project:
  - Instances by state (the same states as Instances), with drifted ones linking to Instances.
  - Waiting for you: runs in `waiting_for_approval`, which start in Phase 2, linking to Activity filtered on that state.
  - The five newest runs.
  - Newest image, last night's backups and capacity (Phase 2) are empty states that say which phase fills them; fleet health points to each instance's host in fleet-cmdb, where scores stay (2026-12-06).
  - Refresh plans the projects and comes back to Overview.
- **Activity → Runs** (`RunList`):
  - Filters by type, instance and state, plus the project from the picker, all in the address. Blank fields are dropped, and a value the console doesn't know is ignored.
  - The instance filter value is `project/name`, unique across projects. It matches runs whose parameters name the instance, plus its project's plans, since a plan checks every instance in its project (P1-DRIFT).
  - Pages hold 50 runs, newer and older, keyset on `(created_at, id)`.
- **Shared pager.** The audit log and the run list share `Keyset`, the pager first written for P1-AUDIT.
- **Live updates.** Both pages refresh themselves (a Turbo refresh on `:runs`) when a run is created or changes state, and Overview also refreshes when a plan updates instances.
