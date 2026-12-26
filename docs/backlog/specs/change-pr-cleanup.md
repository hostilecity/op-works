# CHANGE-PR-CLEANUP: never leave a change's pull request open once the change can't go on

Implementation details for the GitHub issue with this key. Requirements: FR-S.2 (approvals: a change is a pull request), FR-S.1 (runs: only the worker talks to GitHub). The owner reported the bug on 2026-12-15.

## The bug

Two pull requests were left open, both access changes on stg-shadetree, both conflicting with main:

- **#264, change 13** ("Expose application on stg-shadetree"). Its plan was refused because the network project also changed objects outside the access files: "apply main's network project first (tf-config/bin/tf network), then Plan again; nothing was changed". Plan again was only offered on a change that was merged, or approved and then stopped around the merge (`ChangeRequest#plan_again?`), so the change's page showed no button. The owner made a new request (change 14, #266, merged), and #264 stayed open.
- **#267, change 15** ("Grant https on stg-shadetree to instance lb"). Main changed under it, so it conflicted. A pull request that conflicts runs no `pull_request` workflow and can't merge, but the console only made it wait for approval again, or failed it with Plan again still offered. The owner made it again (change 16, #269, merged), and #267 stayed open.

Only a tenant change's pull request was closed by the console (`pull_close`, ACCESS-SEGMENTS part 5). For every other kind, the change's page said "The pull request stays open on GitHub: close it there."

## Scope

- **Every kind's pull request is closed** by the worker's `pull_close` run once its change can't go on: rejected, failed for good, or superseded. `ChangeRequest#close_pull!` starts the run from `reject!`, from `failed!` (when Plan again isn't offered), and when a change is superseded. `Tenant.release!` no longer starts it itself. The run says why on the pull request first ("Closed by the Homelab Cloud console: change #13 was superseded by #266 (change #14)…"). If GitHub refuses the comment, the pull request is closed anyway. Its branch is never deleted.
- **A change can still go on** (`ChangeRequest#pull_live?`) while it is open, merged and pending, or offering Plan again, Resume or a new token. Its pull request is never closed, either by `pull_close` (refused) or by the sweep.
- **Superseded, unmerged.** A change of one instance's file or the version file (`request`, `resize`, `retire`, `agent_version`, `services`, `access`) that failed unmerged is superseded by the next change of the same file:
  - `superseded_by` is set, an audit entry is written (`change_request.superseded`), its token is forgotten and its pull request is closed.
  - At propose time, `propose!` supersedes every such earlier change of the file that was never approved. A new change of the file is only made once no earlier one is pending, so a superseded change could never go on: its branch was built on an older main.
  - An approved change whose apply stopped around the merge may have merged. It's never superseded at propose time: Plan again asks GitHub, and waits while a later change of its file is pending. The sweep supersedes it only once GitHub lists its pull request open (review of #273).
  - The change's page says "Superseded by change #N", and "Nothing was merged: change #N, a later change of its file, took its place."
  - Tenant changes stay their tenant's to end (`Tenant.release!`, `TenantDeletion`). A move and its tidy or revert change end in their own ways (Resume, Revert, Abandon). A `tenant_root` change holds a whole folder. None of these kinds is superseded by file, but each is closed when it is rejected or fails for good.
- **A services check that never got into the instance** fails the change with its pushed head kept, like the refused plan below, so Try again checks the same pull request once the instance lets the console in. Nothing is merged. That is an unreachable host, a refused key, a changed host key, or sudo asking for a password (`Runs::Reach`). A check that got in but didn't finish still waits for approval, since a role that isn't installed yet often can't be checked past its first tasks. A change that already waits on a check that never got in can't be approved, and offers Try again.
- **Unmergeable is final** (`Runs::Final`). Each of these fails the change for good, with its approval cleared so Plan again isn't offered, and a worker run closes its pull request:
  - The apply finds the pull request conflicting with main (GitHub's `mergeable: false`, `mergeable_state: "dirty"`). It checks while CI hasn't started, since GitHub runs no workflow on a conflicting pull request, and when GitHub refuses the merge.
  - Plan again finds an approved change's pull request wasn't merged (`recover_merge`). Before, the change failed with Plan again still offered, so the same refusal came back each time.
- **Plan again on a refused plan** (the owner's #264):
  - The access plan's refusal for objects outside the access files is a `Runs::Failure` with `plan_again: true`. The propose run keeps the pushed head (`replan_head_sha`), so `plan_again?` is true. Only that refusal asks for it: its remedy is outside the change (main's network project applied by hand), and the same head then plans clean.
  - Plan again runs the propose job, which plans that head again rather than writing a new branch:
    - GitHub must say the pull request is open and not conflicting.
    - The branch is fetched into a clone of main, and its head must be the one pushed.
    - The plan binds to that head and its parent, as the first plan did. If main moved since, the apply finds it so after the merge, and a plan that isn't identical waits for approval (FR-S.2).
    - Anything else (closed, merged outside the console, conflicting, moved) fails the change for good and closes the pull request.
  - The change's page offers Plan again, and Reject beside it (`reject!` takes a `replan?` change). Rejecting closes the pull request.
  - If the owner makes a new request instead, the refused change is superseded by it.
  - The bell's "Apply failed: plan again" item says "plan refused" for such a change.
- **A pull request GitHub says is merged** while the console has its change unmerged: `pull_close` closes nothing and fails, loudly, for the owner to settle by hand.
- **Said once.** The comment is skipped when a console comment ("Closed by the Homelab Cloud console") is already on the pull request, as after a close that failed, or a `pull_close` run and a sweep at once.
- **The sweep** (`pull_reconcile`, a new job type; `PullReconcileScheduleJob` hourly at minute 27, `config/recurring.yml`), on the worker with GitHub's token:
  1. Lists the open pull requests into main (every page, up to 1,000; more fails the run) and keeps those from a `console/change-<id>` branch in this repository. Every other pull request is left out and never read again or touched.
  2. Supersedes failed changes that a later change of their file has passed (`ChangeRequest.supersede_passed!`), each by the first change after it: an approved one only if its pull request is in that list. These are the changes left before this issue. It starts no `pull_close` run for them: step 3 closes them.
  3. Closes each one whose change is:
     - missing, with an id no higher than the console's newest change: "it has no change #N" (a higher id may be another console's, or newer than a restored backup, and is left open);
     - merged through another pull request: "merged through #M";
     - not `pull_live?`: the change's own note, "Superseded by #N" when known.
  4. Leaves the rest open, logging why: a live change's, and a merged change's own pull request if GitHub still shows it open.

  A pull request GitHub fails on is logged and the sweep goes on; the run fails at the end, naming them. It deletes no branch. One sweep runs at a time. It's skipped while GitHub isn't set up.

## Changes 13 and 15 on the first sweep

- Change 13: failed, unmerged, never approved. Change 14 is the next change of `access_stg-shadetree.tf`. The sweep supersedes 13 by 14, and closes #264 with "superseded by #266 (change #14)".
- Change 15: either rejected, or failed with its approval still set, so that Plan again was still offered. Change 16 is the next change of the file. A failed change 15 is superseded by 16, and #267 is closed with "superseded by #269 (change #16)". A rejected one keeps its state, and #267 is closed with "rejected in the console".

`spec/jobs/pull_reconcile_job_spec.rb` builds both as they were left and checks the sweep closes them on its first run.

## Data

- `change_requests.superseded_by_id`: a foreign key to the later change, nullified if that change is deleted.
- `change_requests.replan_head_sha`: the head Plan again plans again.
- `runs_job_type_listed` gains `pull_reconcile`.

## Edge cases

- **A change whose merge happened unrecorded** (approved, the answer lost) isn't superseded unless its pull request is listed open. If GitHub says a closed change's pull request is merged anyway, `pull_close` fails, naming it, for the owner to settle.
- **A pull request that GitHub hasn't computed mergeability for yet** (`mergeable: null`): not conflicting. The CI wait goes on and the next look asks again. If GitHub can't be read, the wait or the refusal goes on as before.
- **A database restored from an older backup, or a second console on the repository**: a pull request whose change id is above the newest change is left open. One whose change id was reused (its `pr_number` differs) is closed only if that change can't go on.
- **A comment refused** (the token lacks Pull requests: write on issues' comments): the pull request is still closed. Closing needs Pull requests: write, which the integration already has.

## As built: a services change whose worker stops

`Runs.fail_change`, called when `recover_interrupted!` ends a run whose worker stopped or whose job was never queued, also maps `service_propose` to `proposing` and `service_apply` to `applying`. Before, the change stayed proposing or applying with no run left, and held its instance's services file. The change now fails, and `failed!` does the rest: Try again when it's merged or approved, otherwise its pull request is closed. Found while mapping states for [CHANGE-STEPS](change-steps.md) (2026-12-21).

A change that was already stuck when this shipped has an ended run, which `recover_interrupted!` doesn't see again: it has to be settled by hand.

## Decisions for the owner

- ADR 0003 lists the worker's job types. `pull_close` (ACCESS-SEGMENTS part 5) and now `pull_reconcile` aren't in its list. Both open GitHub's token alone and take one change, or nothing. The ADR's list could be amended to name them.
- Plan again on an unmerged change re-plans its pushed head. It doesn't rebuild the branch on a newer main, since that would need a force-push. A change whose head is behind main gets a second approval after its merge when its plan isn't identical (owner, 2026-12-26), and one that conflicts is closed and must be made again.
