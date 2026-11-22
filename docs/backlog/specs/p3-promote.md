# P3-PROMOTE: promote and retire images

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-3.3, AC-3.3).

## Scope

- Retire builds older than a set age (default 8 weeks) and unused.

## Acceptance criteria

- [ ] After promotion, the next requested VM is built from the new image and its page names the image (AC-3.3).
- [ ] A build still used by an instance is never removed.
