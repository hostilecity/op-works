# SERVICES-CHECK-APPROVE: Check and approve a VM's services when a refused first install has no other way on

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-4.2, FR-S.2). Decisions: [ADR 0009](../../decisions/0009-service-catalog-from-ansible-roles.md) (and its SERVICES-MARKETPLACE amendment), [ADR 0003](../../decisions/0003-web-and-worker-split.md). Follows [SERVICES-MARKETPLACE](services-marketplace.md) (PR #300).

The owner (2026-12-16): a requested VM's first install (`service_install`) is refused, as needing approval, when main's services file or `ansible/` tree changed after the request's approval. The refusal said "open a services change from its Services tab", but for a service with no settings (Docker) Edit settings can't open one, Install isn't offered (it's on main) and Retry is rightly withheld: the VM was stuck.

## Today

- A services change binds its approval to `ServicesPlan`: the services file's bytes and the `ansible/` tree's id, by SHA-256. `service_propose` writes the file on a branch, opens the pull request and checks it with Ansible (`--check --diff`); `service_apply` merges once CI passed, then applies main only while the fingerprint is the approved one, otherwise it checks main again and the change waits for approval again. A merged change that failed offers Plan again, which checks main.
- Check now (`service_check`) only checks and records drift; it binds nothing and applies nothing.
- `ServicesRequest` refuses a change that leaves the file as main has it ("nothing to change"), so no services change could check and approve main as it is.

## Change

- **Check and approve** opens a services change that writes nothing (`ServicesMainCheck`): its file entry is main's services as last recorded, marked `"main": true` (`ChangeRequest#checks_main?`). It has no pull request and merges nothing. Its propose run checks main as it is now (the path Plan again already takes for a merged change); its page shows that check "of commit … on main", the file as "not written: main's file is checked", and says there is nothing to merge.
- Approval is the existing one: a fresh second factor, bound to the check's fingerprint and commit (`ChangeRequest#approve!`), audited as approved. `service_apply` skips the CI wait and the merge for it and, as for every services change, applies main only while main's file and tree have the approved fingerprint; otherwise it checks again and the change waits again. It ends applied, and the follow-up plan and check run as after any services apply. Proposed and approved are audited as for any change.
- **Where it is offered.** On a failed card, in place of Retry, when Retry can't run: the first install was refused for a changed fingerprint, or a services change applied since, or Check and approve's own apply failed (unmerged with no pull request, it can't be planned again). Beside Check now when no card failed but the latest check found drift, or an apply stopped outside any service. Never while `ServicesRequest` refuses a change (an open change of the file or the VM, a hand-edited file, a held root), nor with no services on main. While it is open the failed card links to it.
- **Words.** The install's refusal now says "Check and approve, on its Services tab, checks main as it is now and installs them once approved". A card refused for a changed fingerprint says so and what Check and approve does; Edit settings is still offered for a service with settings.
- Refused with a reason on the tab: where the tab doesn't offer it, VM access not set up, no services on main, or ServicesRequest's refusal.
- A failed Check and approve change, approved or not, is superseded by the next change of the file (and by the sweep), as an unapproved failed change is: with nothing to merge, there is no unknown merge to wait for.

## ADRs to amend

- ADR 0009, SERVICES-MARKETPLACE amendment: a first install refused for a changed fingerprint goes on through Check and approve (a services change of main as it is) or another services change.

## Out of scope

Applying without a check, or without a second factor; a check of a branch other than main; Check and approve for a VM whose services file was edited by hand (convert it first, as today).
