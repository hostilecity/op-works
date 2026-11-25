# P0-ACCEPT: the spike works by hand

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (AC-0.1, AC-0.2, AC-0.3).

## Context

The console automates only what already works by hand.

## Scope

- Run AC-0.1 to AC-0.3 on disposable VMs and write the delivery note.
- Record build time for the image; it decides whether incremental builds are worth looking at.

## Acceptance criteria

- [ ] AC-0.1 to AC-0.3 each have recorded evidence (command output or screenshots) in the delivery note.
- [ ] Any change of approach found in the spike is recorded as an ADR before Phase 1 starts.
