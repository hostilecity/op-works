# P5-AGENT: backup agent, keys and targets

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-5.2, FR-5.3, AC-5.2).

## Context

[ADR 0007](../../decisions/0007-backups-with-restic.md). OQ-2 picks the provider first.

## Scope

- restic repository per VM per target; repository password held by the worker and installed by the role.
- Object Lock not enabled (spike later).

## Acceptance criteria

- [ ] Using a VM's offsite key to delete a snapshot is refused by the provider (AC-5.2).
- [ ] Adding a target runs a test that writes, reads and fails to delete a small object.
