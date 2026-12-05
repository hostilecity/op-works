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

## Notes from implementation

- **`ChangeRequest`** holds the generated files to write or delete, and moves proposing → waiting_for_approval → applying → applied, or rejected or failed. Request a VM and Resize and retire (P2-REQUEST, P2-RESIZE) create one with `ChangeRequest.propose!`.
- **Propose run** (new job type `propose`, read-only on infrastructure):
  - clones main and writes the files on `console/change-<id>` with `Generated::Writer` (FR-2.4);
  - commits as "Homelab Cloud console", pushes with the token in the environment only, and opens the pull request;
  - plans the head and records the plan's **fingerprint**: SHA-256 of each managed resource's address, actions and planned values, plus changed outputs. Refreshed "before" values are left out, because they move between two plans without the change being different.
- **Approval** (`ChangeRequestsController#approve`) needs a fresh second factor, asked even inside the step-up window. It binds to:
  - the fingerprint shown on the page (a plan replaced since then can't be approved);
  - the head commit;
  - main's commit under it.
- **Apply run:**
  - **Merge.** It merges the pull request only when every Infra CI check passed on the approved head, and only that head (GitHub refuses if the branch moved). Otherwise the change waits for a new approval with the same plan.
  - **Plan the merge.** It clones main and plans holding the state lock. **Main moved** if main isn't the merge commit, or the merge commit's first parent isn't the approved base. For a change approved again after merging, it moved if main isn't the approved commit.
  - **Apply or wait.** If main moved, or the fingerprint differs, the new plan waits for approval and nothing is applied (the run fails with `needs_approval`). Otherwise it applies the saved plan file exactly and starts a plan of main to refresh the instances.
- **Protection.** A plan that destroys or replaces a protected instance is refused at propose and at apply (`refused`).
- **Plan again.** A change merged but not applied (its apply failed) offers "Plan again". That plans main, which already holds the change, and waits for a new approval.
- **Pull request link.** It's built from the configured repository and the number, never from a URL GitHub sent back.
- **GitHub token** needs contents and pull requests (read and write) and checks (read). There's no branch protection on this plan, so the merge is the console's own gate.
- **Overview's "Waiting for you"** lists the changes waiting for approval.
