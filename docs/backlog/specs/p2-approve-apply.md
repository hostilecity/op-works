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
- [ ] If `main` moved after the plan, the apply plans again. An identical plan no longer needs a second approval when main has moved (owner, 2026-12-26); any other waits for one.

## Notes from implementation

- **`ChangeRequest`** holds the generated files to write or delete, and moves proposing → waiting_for_approval → applying → applied, or rejected or failed. Request a VM and Resize and retire (P2-REQUEST, P2-RESIZE) create one with `ChangeRequest.propose!`.
- **Propose run** (new job type `propose`, read-only on infrastructure):
  - clones main and writes the files on `console/change-<id>` with `Generated::Writer` (FR-2.4);
  - commits as "Homelab Cloud console", pushes with the token in the environment only, and opens the pull request;
  - plans the head and records the plan's **fingerprint**: HMAC-SHA256 (keyed from `SECRET_KEY_BASE`, since planned values hold sensitive ones in clear) of each managed resource's address, deposed key, index, actions and planned values, plus changed outputs. For an update, also each setting that differs and its value before (2026-12-23): approving a disk's 20 to 40 GB isn't approving 30 to 40, nor putting back a CPU changed by hand since. Other refreshed "before" values are left out, because they move between two plans without the change being different. So are the planned values of an update that only report on the thing as it is and that the plan leaves as read, such as a VM's guest addresses and configuration version (`PlanSettings.reported?`, 2026-12-23). What shows what the apply would do stays: which VM, disk or card, `reboot_required`, `power_state`, and VMware Tools' state when a network card changes or the VM is powered off. A setting a file can set, a hidden or unknown one, and every one of a type the tables don't have stay too. An approval from before that binds to the reported values as well, so it holds only while they are the same; else the new plan waits for approval;
- **Approval** (`ChangeRequestsController#approve`) needs a fresh second factor, asked even inside the step-up window. It binds to:
  - the fingerprint shown on the page (a plan replaced since then can't be approved);
  - the head commit;
  - main's commit under it.
- **Apply run:**
  - **Merge.** It merges the pull request only when the required check (`Infra CI`, the workflow's final job) passed on the approved head, and only that head (GitHub refuses if the branch moved). Other apps' check runs don't count, and of several runs of a workflow on that head, only the newest does (2026-12-26). Otherwise the change waits for a new approval with the same plan. If the merge's answer is lost, GitHub's record of the pull request decides whether it was merged at the approved head.
  - **Plan the merge.** It clones main and plans holding the state lock. **Main moved** if main isn't the merge commit, or the merge commit's first parent isn't the approved base. For a change approved again after merging, it moved if main isn't the approved commit.
  - **Main moved, and the plan is identical** (owner, 2026-12-26; `Runs::MainMoved`). The change goes on under the approval it has, and the run's log and the activity record say so. How the console tells, and when in doubt it asks:
    - **What the plan is made from** is the same in git as in the approved plan's commit: each of the change's roots, its lock file included; `tf-config/modules`; `tf-config/shared.tfvars`; the volumes' script that cloud-init embeds; and the change's own files, wherever they are. A value only "known after apply" is in no plan, so the code behind it must be the same. The tenants file counts whole for the host root and the network project, and only by its own entry for a tenant's root, so a tenant made meanwhile asks nothing of the others.
    - **What Ansible does after it.** `ansible/` is the same too, for each kind of change that Ansible may follow. A tunnel's routes get their addresses from the instance files they point to, in any tenant (`ansible/inventory.py`). So every `tf-config/{projects,tenants}/*/instance_*.tf` is the same too, for a rename, and for a request or a rebuild whose services include a tunnel. For a rename, so is every services file, since it points tunnels at the instance.
    - **The plan.** Its fingerprint is the approved one, and so is a second one kept beside it (`plan_exact_hash`), of what an apply acts on and the first leaves out: what is imported, the records that move, what exactly is deleted, made again or forgotten, data read during the apply, which provider and which Terraform, what is unknown of an output, and every variable but the tenants file's. So a credential replaced in Settings, or an allow list changed since, asks again. A plan that isn't whole, or has a part the console doesn't read, never matches.
    - **A request's services are installed later,** in a run of their own (`Runs::ServiceInstallJob`), and a rebuild's too. That run reads main as it is by then, and checks only that the instance's services file and `ansible/` are the ones at the apply. It doesn't look at other tenants' instance files again.
    - A plan from before this, and an approved commit that isn't in main's last 50, ask. A power-off nobody was asked about, a replaced console key and every refusal are looked at as before, on the new plan.
  - **Apply or wait.** If main moved otherwise, the fingerprint differs, or the plan powers off an instance and the approval didn't ask about it, the new plan waits for approval and nothing is applied (the run fails with `needs_approval`). Otherwise it applies the saved plan file exactly and starts a plan of main to refresh the instances.
- **Protection.** A plan that destroys or replaces a protected instance is refused at propose and at apply (`refused`).
- **Plan again.** A change merged but not applied, or whose apply stopped around the merge, offers "Plan again". That asks GitHub whether the merge happened, plans main, and waits for a new approval. A change that failed before its merge needs a new request; its pull request stays open for the owner to close.
- **Recovery.** A propose or apply run the worker stopped during (`recover_interrupted!`) fails its change too.
- **Waiting pages don't refresh themselves**, so no newer plan can slip under a code being typed. A stale page's approval is refused.
- **No operator address** goes into pull requests or merge commits, which are permanent.
- **Pull request link.** It's built from the configured repository and the number, never from a URL GitHub sent back.
- **GitHub token** needs contents and pull requests (read and write) and actions (read): Infra CI's result is read from its workflow runs, since fine-grained tokens can't have Checks. There's no branch protection on this plan, so the merge is the console's own gate.
- **Overview's "Waiting for you"** lists the changes waiting for approval.
- **Latest run (owner, 2026-12-11).** The change page links the newest run started for the change (found by its `change_request` parameter, so a plan still running counts), and shows the apply run in its own card unless that run is the plan now waiting.
