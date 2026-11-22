# P2-APPROVE-APPLY: approve, merge and apply from main

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.2, AC-2.4).

## Context

[ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md)

## Scope

- Worker opens the PR through the GitHub integration, plans on the PR head, records the plan hash.
- Approval merges the PR, then the worker checks out the merge commit, re-plans, compares with the approved plan, and applies.
- Refuse any plan that destroys a protected instance.

## Acceptance criteria

- [ ] An apply cannot run from an unmerged branch, and an approval without a valid second factor is refused (AC-2.4).
- [ ] If `main` moved after the plan, the apply waits for a new plan and approval.
