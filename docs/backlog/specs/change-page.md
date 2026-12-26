# CHANGE-PAGE: one change page that says plainly what changes

Implementation details for the GitHub issue with this key. Requirements: FR-S.2, FR-S.6. First of three: then [CHANGE-STEPS](change-steps.md) and [ACTIVITY-CHANGES](activity-changes.md). The inventory below is of main at `1d850d7`.

## Owner decisions (owner, 2026-12-21)

1. **The change is the story, runs are its steps.** One change page is followed from start to finish; the runs become steps inside it.
2. **Technical details starts closed**, and opens automatically when something is being deleted or replaced.

Changes and runs work well functionally and stay as they are; this is about how they look.

## Mockups

In `docs/mockups/console/`, with `changes.css`: `change-waiting.html`, `change-waiting-details.html`, `change-waiting-request.html`, `change-waiting-delete.html`, `change-running.html`, `change-done.html`, `change-failed.html`, `change-power.html`, `change-approve-again.html`, `change-move.html`, and `change-states.html` for every other state. They replace `run.html` and `instance-move-run.html` once built.

## Rules

The screens follow the [Screen principles](../../mockups/README.md) (owner, 2026-12-21). For a change, they mean:

- **Function is unchanged:** approvals bound to the plan's fingerprint, the fresh second factor, plan checks, the power-off confirmation, Plan again, Reject, retries, holds, audit entries, and no live refresh while a change waits for approval.
- **The summary comes from the checked plan**, never from the request alone.
- **"Nothing else changes"** shows only when every action of that plan is described in the summary.
- **What the summary can't describe is shown in full** under "Also changes, from outside this request", or "Also changes" for a setting of the change's own instance: address, action and changed values. For something the rows above describe, only the settings they don't say (2026-12-23); for anything else, every one. Nothing is hidden or counted as "and 3 more".
- Mechanics (the plan, pull request, files, commits) are in Technical details only, except inside an undescribed action or a message shown as it came. No paragraphs on how approval works.
- Elapsed times only, never estimates.

## The summary

Today a run keeps only the plan's counts (`Runs::TerraformPlan#summary`) and its text in the log, so the page has nothing to build a summary from. The worker builds one while it has the plan's JSON, and stores it in the same update as `plan_hash` (`ChangeRequest#waiting_on!`), so the two always describe the same plan.

- **Input:** `managed_changes` of each root's plan, changed outputs included. Values Terraform marks sensitive are never stored; the summary says "a hidden value".
- **Output:** differences (label, before, after), effects, and undescribed actions. An action is described only when a rule for that kind and resource type takes it and each setting it changes is really on the page: its value before and after, in words that a row or an effect has and that differ (`ChangeSummary#vouched?`). A rule can't claim a setting it doesn't show. The one exception is a short list of harmless settings, each with its reason and its test (`Runs::ChangeSummary::Harmless`); `change_settings_spec.rb` changes every setting of every described type in turn and holds the same exceptions.
- **The plan as a whole:** one Terraform marks errored or incomplete is never complete. What changed outside Terraform on something the plan acts on is listed. A record that only moves is mentioned.
- **An empty plan** whose approval still does something says what: a grow whose disk grew already grows its filesystem, and a rebuild whose instance is made already sets up its volumes and services.
- **Restarts** come from the same facts as `power_off?`, per instance, so an instance named on main's behalf is named too. One that is off for a volume's grow restarts only if it is turned on before the apply, and the page says so.
- **Services** have no Terraform plan. Their differences are the services file at the approved commit against main's; the approval binds to that file. Ansible's check only counts tasks, so a services change says "N things to change on db-1", over all its checks, a removal's own included, and never "Nothing else changes". A check that didn't finish says to read the log first, with View log.
- **A request's services** come from the services file in its approved commit; the rest from the plan.
- **An allow list's addresses** come from the console, as today: the plan hides them.
- **Technical details opens** when any action of the plan deletes or replaces, a single rule or DNS record included (owner, 2026-12-21).
- **Changes from before this ships** have no stored summary: the page shows the stored title and the plan's counts, with Technical details open.

- **Stored** in `change_requests.plan_summary`, marked with the plan's fingerprint: the page shows it only while that is the change's `plan_hash`. One that can't be made is none at all, and the page then reads as for a change from before.
- **What a new thing sets without being asked** (a provider's defaults, and what only the provider sets) is known from the providers' schemas at the versions the roots lock (`Runs::PlanSettings`). A setting that isn't there, or differs from its default, has no rule.
- **An undescribed setting's value** is shown only when it is known to hold no secret (the same list). Any other is named, with "a value not shown here"; the plan's own text is in Technical details.
- **A rebuild record** (`terraform_data.rebuild`, VOLUME-REBUILD) the first plan adds to every instance changes nothing on them: one line says so, whatever the change.

`title` stays as it is, since commits and pull requests use it. The page's title is worked out from the kind and the files, in three forms: Grow, Growing, Grew.

## Every kind

A title about a volume says "volume" (owner, 2026-12-21): "Delete logs on db-1" reads like deleting log files.

Restarts apply only when the plan shows them. Steps are in [CHANGE-STEPS](change-steps.md).

| Kind | Plain title | Before → after | Disruptive |
|---|---|---|---|
| `request` | Create web-1 | One row each: size, system and image, address, volumes (new or attached from), services | None |
| `resize`, vCPU or memory | Resize web-1 | 2 → 4 vCPU; 4 → 8 GB | web-1 restarts |
| `resize`, disk only | Grow web-1's system disk | 40 → 60 GB | None, unless the plan powers it off |
| `rebuild` | Rebuild db-1 | Image → image, and any size or network that changes with it | "db-1 is replaced: everything on its system disk is erased, for good", naming the services whose data is there; its volumes are kept; it's down until it's done; its IP address may change, at its first rebuild. Whether it was backed up first is said beside them |
| `retire` | Retire old-1 | old-1 → Deleted; its address, tunnel and Cloudflare Access when it has them; "Kept: volume data, 50 GB" | old-1 and its system disk are erased, for good |
| `volume_add` | Add volume data to web-1 | New volume, 50 GB | web-1 restarts, the first time only (`disk.EnableUUID`) |
| `volume_attach` | Attach volume data to web-1 | Unattached → web-1 | The same |
| `volume_grow` | Grow volume data on db-1 | 20 → 40 GB | db-1 restarts, when attached and running |
| `volume_delete` | Delete volume logs on db-1 | 10 GB → Deleted | Everything on this volume is erased, for good |
| `services`, install, edit, remove | Install Docker on app-1; Change PostgreSQL on db-1; Remove the runner from ci-1 | Service and each input changed; secrets by name only | What a removal's check says: the runner finishes its job first, the tunnel's hostnames stop working |
| `services`, whole file | Change services on db-1 | One row per service | As above |
| `services`, backups | Change backups on db-1 | Method, times, kept for | None |
| `services`, Check and approve | Bring db-1's services up to date | What the check found | None known |
| `services`, tunnel route | Route app.example.net to web-1 | Hostname → instance and port | A removed hostname stops working |
| `access` | Allow lab into app; Allow app out to package-mirrors; Remove lab's rule in app; Edit a rule or a note | Each rule added, removed or edited | A removed rule closes that traffic |
| `access` beside a retire | Remove old-1's rules | Each rule removed | As above |
| `access_migrate` | Move app's rules together | "Rules stay the same" | None: the plan check proves it |
| `access_control` | Protect app.example.net; Edit its policy; Bypass a path; Remove protection; Install or remove Cloudflare Access | Hostname, who gets in, session, paths | A hostname that loses protection is open to anyone |
| `access_list` | Save allow list office | Addresses added and removed | Removed people lose access |
| `tenant`, create | Create tenant shop | Name, posture, address range | None |
| `tenant`, assign | Finish setting up shop | Address range served, starting rules | None |
| `tenant`, root | Prepare shop for instances | "Nothing changes on the network" | None |
| `tenant`, drop | Remove shop's rules and addresses | Each removed | shop's network stops working |
| `tenant`, remove | Delete tenant shop | shop → Deleted; its range is free again | None left |
| `tenant_root` | Delete tenant lab (Legacy) | lab → Deleted | "It holds nothing" (checked) |
| `rename` | Rename web-1 to shop-1; Change web-1's DNS name to store.example.net | Name web-1 → shop-1; DNS name, old → new | The old DNS name stops working right away; public hostnames and access rules that reach it are interrupted briefly |
| `move` | Move app-1 to shop | Tenant lab → shop; address → a new one in shop's range; its DNS name, which points to the new address once it has moved | app-1 restarts, unless it's already on shop's range |
| `tidy` | Tidy up after moving app-1 | "Nothing changes" (checked) | None |
| `revert` | Undo moving app-1 | "Nothing changes": app-1 stays in lab (checked) | None |
| `agent_version` | Fleet agent 0.2.0 for new instances | The release | History, read only |

A kind or attribute without a rule falls to "shown in full", never to silence.

## Every state

| Today | Becomes |
|---|---|
| `proposing`: "Opening the pull request and planning it" | **Checking.** You can approve once this is checked |
| `proposing` with `fleet_state` registering | Checking; old changes only |
| `waiting_for_approval` | **Needs you**, with the summary and Approve |
| The same, `needs_power_off` | Plus the required tick box, "db-1 can be powered off for this" |
| The same, `tidy` | No code, as today |
| The same, `checks_main?` or `access_list` | The same page; Technical details says there's nothing to merge |
| The same, `unfinished_save?` | No Reject, and one line: "This was started before, so it can't be rejected" |
| The same, after a refusal before the merge (CI failed, cancelled, not started, too slow; GitHub refused; a root held; a deletion's recheck) | **Needs you**, "Tests failed, so nothing was done", or that refusal's own sentence, and Approve |
| The same, after the plan differed, or main moved and it can't be told to be identical | **Needs you**, "Something changed since you approved, so nothing was done. Check it and approve again" |
| The same, a delete's volume left unmounted | That sentence, and "Volume logs is disconnected from db-1 until this is approved" |
| The same, a services change whose check never got into the instance (from before such a check failed the change) | **Needs you**, what to do in one line ("Can't sign in to db-1: …"), Try again and Reject, no Approve |
| Approve from a stale page | "Something changed since you opened this page. Check it and approve again" |
| Approve refused: volume in use, move or deletion no longer fits, box not ticked | The reason, on the page |
| Second factor not set up, locked, wrong, reused, expired | Unchanged: the shared code box's own messages |
| `applying`, waiting for CI | **In progress** at Final checks, "Waiting for tests to pass", Reject while it's parked |
| `applying`, waiting for an earlier apply | "Waiting for Resize web-1 to finish", Reject while it's parked |
| `applying` | **In progress**, with steps |
| A merged move | The same, and "Other changes to lab, shop and the network rules wait until this is done" |
| `applied` | **Done** |
| `applied`, a follow-up run running or failed | In progress, or **Needs attention** with that run's retry (CHANGE-STEPS) |
| `applied`, `filesystem_ungrown_at` | "db-1 is off. The filesystem grows once it's running." |
| `failed`, merged: Plan again | **Needs attention**: the failed step, what is known to have changed, Try again |
| `failed`, approved, merge unknown: Plan again | "Nothing was touched. Try again finds out where it stopped", when that is recorded (below) |
| `failed`, `replan?`: Plan again or Reject | "Couldn't check this change", its full reason, Try again, Reject |
| `failed`, a services check or apply that never got into the instance (`Runs::Reach`) | "Nothing was changed on db-1", what to do in one line, with links to Instance access and its runbook when they help, Try again; Reject too while unmerged. If anything ran before, there or elsewhere, "may be partly changed" as below |
| `failed`, a merged Delete of an attached volume | Its reason: revert its pull request. Once a plan since the merge finds the volume on main and in state again, and nothing was touched: "Volume logs is on db-1 on main again. Reject this change", Reject, no Try again |
| `failed`, `unfinished_save?` | "Allow list office is half saved", Try again, no Reject |
| `failed`, the agent already uninstalled | "The fleet agent is gone from db-1. The rest didn't finish", Try again |
| `failed`, Check and approve | **Not done**: "Nothing was done", with a link to the instance's Services tab |
| `failed` for good (conflict, closed pull request, refused plan) | **Not done**, its reason, "Make the change again". Not under Needs you, as today |
| `volume_powered_off_at`, within the hour | "db-1 is still off" when known, else "db-1 may be off"; Try again starts it first. "db-1's power is how I want it" stays as the second button |
| `volume_powered_off_at`, later | "db-1 may be off", and that button first. Try again shows once it's pressed: until then today's Plan again is always refused |
| The worker stopped mid-run | "The console stopped partway", as any failure above |
| `rejected` | **Rejected**, by whom; after a partial apply, "What was done already stays done" |
| `superseded` by a later change | **Replaced**, with a link to it |
| `superseded`, a reverted move | **Undone**, with a link to the change that did it |
| `superseded` by its tenant's deletion | **Replaced** by the tenant's deletion |
| Move failed at step 1, nothing imported | Resume (code), Undo the move (today's Revert) |
| Move failed at step 1, imported or not read | Resume (code), Abandon (code and name typed); Undo after it |
| Move failed at steps 2 to 5 | Resume (code) only, and one line: "To put app-1 back, finish this, then move it again", or for a legacy source, "lab takes no instances back" |
| An open revert, or an abandon running | "Undoing this move is waiting for you", or "Abandoning…"; no Resume meanwhile |
| Move applied | Done, its new address, what may hold the old one, the tidy change or the button that opens it |
| fleet-cmdb: retiring, retired | A step, running or done |
| fleet-cmdb: `absent`, `by_hand` | **Done**, with a note and its link: nothing here can be tried again |
| fleet-cmdb: `unchecked`, `retire_failed` | **Needs attention**, one sentence, its link and Try again. The name-in-use refusal stays |
| `agent_version` | **History**, read only |

**"Nothing was touched"** goes only by a record: `change_requests.touched_at`, written just before an apply first does anything (a play that isn't a check, a volume's disconnect, a shutdown, Terraform's apply). A run that ended as refused proves nothing, since a removal may have run before it. A change from before the record, once an apply of it ran, may be partly changed.

"What is known to have changed" says only what a finished step or the failure recorded. If the step that failed may have done part of its work, it says "may be partly changed". The failure's own text always shows: as the reason, or word for word.

**Try again** is Plan again: it checks again and asks for a new approval. When a retry needs no approval (a follow-up run), it's today's Retry.

## Where each fact goes

| On today's change page | In the new page |
|---|---|
| Title, change number | Headline, breadcrumb |
| State, failure | Status, and the attention card |
| Tenant or root | Tenant beside the requester; a system root in Technical details |
| Latest run | The current step; Technical details, Runs |
| Powered-off notice and its button | The attention card |
| Link from a tidy or revert to its move | Under the headline |
| Plan summary, full log, what was planned and at which commit | Technical details, Plan and commits |
| `terraform plan` said to be of main, of the head, or of the commit before a deletion | Technical details, beside the commit |
| Allow list's addresses | The summary |
| Apply's state, summary and log | Steps; Technical details, Runs |
| Changed files and their tags, a deleted folder's file names, "nothing to merge" notes | Technical details, Changed files |
| Pull request link | Technical details |
| What approval does, per kind | Not repeated: Final checks is that work, and its log says it. It stays in the docs |
| Power-off confirmation, code box, Approve, Reject and its confirmation | Under the summary |
| Approved by and when, requested by, rejected by | Under the headline |
| fleet-cmdb card: state, note, run, host link, retry | A step, or the attention card; the run in Technical details |
| Move: from, to, folders | Summary; folders in Technical details |
| Move: import addresses, port group, what each step does | Technical details, Move |
| Move: held roots | One line, by tenant name; folders in Technical details |
| Move: Resume, Revert, Abandon, when they were checked, tidy | The attention card; the state's addresses and check time in Technical details |

Alert emails carry no link to a change or a run today: they name a page in words and end with the console's address. They don't change.

## Out of scope

New actions, new states, changes to what a job does, and anything about image promotion, which isn't a change request.

## Answered

- **(owner, 2026-12-21)** Technical details opens for any delete or replace in the plan, a single rule or DNS record included.
- **(owner, 2026-12-21)** FR-2.2 and `proposal.md`, which said the console shows the plan next to the diff, are amended to this design.

Proposed by the design, approved with the mockups (2026-12-21):

- **Reject on a change that was merged and waits again.** Its confirmation says today that nothing is merged, though main already holds the change. The button stays, and the sentence becomes "The change stays saved but isn't carried out".
- **Approve, Try again and Resume** land on the change's page once CHANGE-STEPS ships; until then, on the run's page as today.
- **No marker for what's new** when a change needs approving again, for now. The page shows the whole current summary.
