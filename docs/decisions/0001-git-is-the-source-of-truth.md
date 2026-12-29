# ADR 0001: Git is the source of truth

- Status: Proposed; one exception made by [ADR 0023](0023-tenants-own-roots-cross-state-moves.md), approved by the owner on 2026-12-13: abandoning a half-imported move between tenants runs `terraform state rm` of exactly its import addresses, under the target root's lock, as a console run the owner starts with a second factor, followed by a reviewed Revert; **a second exception made by ACCESS-PORTS (owner's decision of 2026-12-16, option A), approved by the owner on 2026-12-16 (merged in pull requests #299 and #302; mockups #284): the ports a VM exposes live only in the console's database** (below, "Exception: exposed ports"); **a third exception made by CLOUDFLARE-ACCESS-SERVICE ([ADR 0025](0025-cloudflare-access-allow-lists.md)), approved by the owner on 2026-12-17 (mockup pull request #317): the email addresses on Cloudflare Access allow lists live only in the console's database** (below, "Exception: Cloudflare Access allow lists"); **a fourth exception made by INSTANCE-REBOOT, for the owner's approval with its build: rebooting an instance** (below, "Exception: rebooting an instance"); **a fifth exception made by INSTANCE-MAINTENANCE, for the owner's approval with its build: which instances are in maintenance** (below, "Exception: maintenance mode"), **and the JSON their visitors get, which the owner approved keeping out of git on 2026-12-27** (MAINTENANCE-JSON); **a sixth exception, whose design the owner approved on 2026-12-23 and which is not built yet: the worker takes a volume's disk off its VM through the vSphere API** (below, "Exception: detaching a volume"); **a seventh exception made by INSTANCE-POWER, whose rules the owner decided on 2026-12-26: stopping and starting an instance** (below, "Exception: stopping and starting an instance"); **an amendment made by APPLY-MAIN, approved by the owner on 2026-12-26: a change made with Put it back applies `main` as it is, with no commit or pull request of its own** (below, "Amendment: applying main as it is"); **an eighth exception made by SSH-KEYS and DEPLOY-KEY-INSTANCE, approved by the owner on 2026-12-28: a pull request that only takes an SSH key out of the repository is merged with the code that was entered for that key** (below, "Exception: removing an SSH key")
- Decision issue: DEC-01
- Requirements: `FR-S.1`, `FR-S.2`, `FR-2.2`, `FR-2.3`, `FR-4.2`, `NFR-1`

## Context

Today every VM change is a hand edit to `tf-config/`, a pull request, and a `terraform apply` from a laptop. The console must make that self-service without losing review, history, rollback, or the ability to work without the console.

## Decision

- The console changes infrastructure only by committing generated files to this repository through a pull request. It never writes Terraform state, and never changes vSphere, Cloudflare or DNS except by applying a merged commit.
- Plans run on the pull request's commit and are shown in the console. Applies run only from the merged commit on `main`, after an approval (FR-S.2).
- The console's database holds what git cannot: observed state, runs, approvals, image builds, backup history, the audit log.

Rejected: the console as the source of truth with state written directly (loses review and rollback); Atlantis for plan and apply (good at Terraform, but images, services and backups would still need a worker, so it adds a second system).

## Consequences

- Every change is reviewable on GitHub and revertible with `git revert` and an apply.
- Requests take as long as a plan plus a merge; that is accepted.
- The worker needs a GitHub credential limited to this repository (NFR-1).
- If someone pushes to `main` between plan and apply, the plan is re-run (FR-S.2). *(Amended 2026-12-26, owner: an identical plan no longer needs a second approval when main has moved.)*

## Exception: exposed ports (ACCESS-PORTS, approved)

The owner chose on 2026-12-16 (option A of `docs/backlog/specs/access-ports.md`) that a VM's exposed ports are desired configuration kept only in the console's database (`port_exposures`), not in git:

- Exposing or removing a port is saved at once, audited (`exposure.added`, `exposure.removed`), with no pull request and no approval, because it changes no firewall rule: only a tenant's rules reach OPNsense, through its generated access file and a reviewed change, and each rule copies in the ports it targets, so the file stands alone.
- What is lost working without the console: which ports a VM exposes beyond those a rule targets. Everything that reaches the firewall stays in git.
- Recovery: the console database's backup and restore (the console VM's runbook, ADR 0018).
- Rejected (option B): exposures in a per-tenant `ports_<tenant>.auto.tfvars`, each expose a pull request the worker merges without an approval when its plan is empty: git would keep everything, at the cost of a pull request and a plan per expose and an auto-merge this ADR doesn't allow.

## Exception: Cloudflare Access allow lists (CLOUDFLARE-ACCESS-SERVICE, approved)

Proposed on 2026-12-17 in [ADR 0025](0025-cloudflare-access-allow-lists.md) and approved by the owner the same day (mockup pull request #317); this ADR's decision is otherwise unchanged:

- Cloudflare Access is generated Terraform changed through pull requests as above, but the email addresses on an allow list are kept only in the console's database; the generated file names the list. The worker passes the addresses to Terraform as a sensitive variable at plan and apply, so they are in Terraform state, never in git. The repository is to be published, and an address in git would stay in its history.
- Saving a list has no file to change: it is a change with no pull request whose plans are of main as it is with the new addresses, approved with a fresh second factor and applied like any other. (Amended by [ADR 0006](0006-operator-authentication.md), 2026-12-22: see FR-S.2 for when a new code is needed.)

## Exception: rebooting an instance (INSTANCE-REBOOT, for the owner's approval)

> **Exception: rebooting an instance (INSTANCE-REBOOT).** On an operator's request the worker asks one instance's guest to restart, through vSphere's `RebootGuest`, with no commit and no approval. It changes no configuration: git, Terraform's state and the instance's settings are the same before and after. It covers this one call: no power off, power on or reset.

## Exception: stopping and starting an instance (INSTANCE-POWER; the owner's decisions of 2026-12-26)

> **Exception: stopping and starting an instance (INSTANCE-POWER).** On an operator's request, with a second factor, the worker asks one instance's guest to shut down (`ShutdownGuest`) or turns the instance on (`PowerOnVM_Task`), with no commit and no approval. It covers these two calls: no power off and no reset. That an instance was stopped from the console, when and by whom is kept only in the console's database, and cleared once the instance is seen running. Git doesn't say whether an instance should run, and Terraform's plans don't compare it. Lost without the console: which instances are off on purpose. They then count as needing the owner.
>
> The vSphere provider turns an instance on at the end of every update. When an apply finds one off, the worker stops it again in a run of its own, the same way. After a rebuild that is once the new instance's services are installed.

## Exception: maintenance mode (INSTANCE-MAINTENANCE, for the owner's approval)

> **Exception: maintenance mode (INSTANCE-MAINTENANCE).** Which instances are in maintenance is kept in a file on the tunnel's instance, with a copy in the console's database, and never in git. Turning it on or off changes cloudflared's configuration there with no commit and no approval. It can only send a hostname that an approved change already routes to one fixed page on that instance, and back. DNS, access rules and Cloudflare are not touched. Lost without the console: who turned it on.

**With JSON (MAINTENANCE-JSON).** The owner approved on 2026-12-27 that the JSON is kept out of git, on the tunnel's instance and in the console. The wording below is the build's, its limit of 4 KB included:

> That server on the tunnel's instance sends one fixed page, or JSON and an HTTP code typed in the console. The JSON is public data of at most 4 KB. It is kept with the names, on that instance and in the console's database, never in git, and it is never run or put into a configuration. Lost without the console: the JSON last used, once maintenance is off.

## Exception: detaching a volume (VOLUME-DELETE-ATTACHED; owner, 2026-12-22, design approved 2026-12-23)

The owner chose "the console detaches for you" on 2026-12-22, after a hand test showed that Terraform can't take a volume's disk off a VM created from an image ([ADR 0017](0017-persistent-volumes.md), #386). So one change to vSphere is made by the worker itself, not by applying a commit:

- **Only this:** removing one volume's disk from one VM, keeping its file. Never a file's deletion, and never another device.
- **Git still comes first.** The change is a pull request with an approval, as any other. The worker takes the disk off only once it is merged and main says the volume is unattached. Terraform applies nothing for it, but an empty plan that saves what it read.
- **Terraform state is still never written by the console,** other than by Terraform's own apply.
- The worker's shutdown and power-on around a Grow or a rebuild (ADR 0017) change a VM's power, not its configuration, and are as they were.

## Exception: removing an SSH key (SSH-KEYS, DEPLOY-KEY-INSTANCE; approved by the owner on 2026-12-28)

The owner had picked the same day: "Removing a key needs his code in the dialog, and no approval page. It is still a pull request." This ADR allows a merge only after an approval (FR-S.2), so that needed an exception. He approved it in these words:

> **Exception: removing an SSH key.** A change that only takes an SSH key out of the repo can merge with the code you entered for that key, and no other approval.

It covers nothing else. How it is built:

- **"Only" is checked twice.** The commit deletes that key's file and adds its fingerprint to the instance's list of keys that were taken off, and has no other file. For a key that is on every instance, it is that key's line in `ssh_keys.tfvars`, and its fingerprint in `ssh_keys_removed.yml`. And its plan does nothing, every root's where it has several: no resource, output or import, no record that moves, no rebuild marker, no failed check, and Terraform finished it. Any other change waits for an approval on its page.
- **The code is a new one each time,** and counts for this key, this change and this person, for a day. Trying again after a failure before the merge needs a new code.
- **Rejecting the change ends it.** The key stays.
- **A key that has no file of its own in git yet,** as it was its tenant's, waits for an approval: no key leaves the repository.
- The apply checks the merged commit's plan against the approved one, as for any change.
- **Rotating the console's own key: "One approval covers both"** (the owner, 2026-12-29). The approval to rotate that key also covers the second pull request, which takes its old key off main, once the new backup of the console's database has passed its check. The approval's page names the old key and says so. It covers no other key and nothing else in that pull request, which is checked as above. For the old key's removal alone the day doesn't count, as an instance may be off for weeks. Finishing without an instance asks for a new code, which then stands for that approval. Stopping a rotation takes the new key off main instead: its code is for that, and counts for a day. Once such a change was rejected or failed, another needs a new code.

## Amendment: applying main as it is (APPLY-MAIN; owner, 2026-12-26)

The owner approved on 2026-12-26 that a change made with **Put it back** has no commit of its own:

> **Amendment: applying main as it is (APPLY-MAIN).** The worker may apply a tenant's root from `main` with no new commit and no pull request, when an operator asks for it with **Put it back** and approves its plan. Git doesn't change; what differs from it does.

What he decided the same day:

- **It still needs his approval and his code,** as any change does (FR-S.2).
- **It covers the whole tenant,** and lists every difference before he approves.
- **Not for a merged change that was never applied:** that one has Try again on its own page.
- **Network rules come later.**

How it is built, which is design and not his decision:

- **Why it is needed:** the decision above has every change begin with a commit. This one begins with a difference: something was changed outside the console, or `main` was edited and never applied. Until now that meant a `terraform apply` from a laptop, with none of the console's checks.
- **The approval binds to the plan.** The apply plans `main` again and applies only the approved plan (FR-S.2).
- **Safety refusals:** it never deletes, replaces or forgets anything; never creates an instance or a disk, which would come back empty; and doesn't change an instance that is suspended, which the provider would wake. One that is off is turned on by the provider and stopped again by the worker, as after any change ("Exception: stopping and starting an instance").
- **`main` ahead of what was applied:** when no change of the console's is responsible, the plan includes it, and the change's page says so.
