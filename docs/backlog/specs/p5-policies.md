# P5-POLICIES: backup policies

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.1).

## Context

Screen: [Backups](../../mockups/console/backups.html). OQ-3 may change retention.

## Scope

- Database backups use `pg_dump` in a throwaway container, as today.
- The console's own database gets a policy too (NFR-2).

## Acceptance criteria

- [ ] Attaching a policy to an instance installs the backup agent and its timer through a pull request.
- [ ] The Standard policy keeps 30 days plus the oldest of each month for a year.
