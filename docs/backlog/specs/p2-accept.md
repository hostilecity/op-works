# P2-ACCEPT: Phase 2 acceptance and delivery note

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (AC-2.1, AC-2.2, AC-2.3, AC-2.4).

## Context

Gate for Phase 3.

## Scope

- Run each criterion on disposable VMs.

## Acceptance criteria

- [ ] AC-2.1 to AC-2.4 each have recorded evidence in the delivery note.
- [ ] One real VM (for example a staging app) was created through the console.

## Notes from implementation

- The delivery note is [`docs/delivery/phase-2.md`](../../delivery/phase-2.md). It follows Phase 1's note:
  - What tests prove is recorded with the specs.
  - What only the running console and host can prove is a checklist, with a blank Result for each step.
  - Disposable VM `accept-p2` covers AC-2.1 to AC-2.3 and is retired at the end.
- The second half of NFR-5, a plan for one generated file in under two minutes, is a step under AC-2.1.
- Acceptance waits on the Phase 1 deploy (#84) and the owner actions listed in the note.
