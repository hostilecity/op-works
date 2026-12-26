# TOPBAR-BELL: a top bar without search or Help, and a bell for what needs you

Implementation details for the GitHub issue with this key. Requirements: FR-1.4 (what is waiting for approval), FR-S.6 (the top bar). Mockups: `docs/mockups/console/topbar-bell.html` (open), `topbar-bell-empty.html` (nothing waiting), and the closed bell on every PROJECT-PAGES mockup, with `topbar.css`. The owner decided this on 2026-12-12.

**Changed by [OVERVIEW-V2](overview-v2.md) (2026-12-23):** Backups and Instances needing attention list each trouble once, with the instances that have it, not each instance with its chips; a database without a backup is one; failed drift checks of several tenants are one item. The Overview shows the same items.

**Changed by [FIND-ANYTHING](find-anything.md) (2026-12-26):** the owner chose to have a search box in the top bar again, one that works. It isn't built yet.

## Scope

- **The top bar** (`app/views/shared/_top_bar.html.erb`) keeps the logo link and the account menu, and loses:
  - the search box, which was never built (a disabled input);
  - the Help button, which did nothing;
  - the `help` and `search` icons in `ApplicationHelper::ICONS`, once nothing uses them.

  The project chooser goes with PROJECT-PAGES, which replaces it; until then it stays as it is.
- **The bell** becomes "what needs you, live": a count badge and a disclosure (`<details>`, like the account menu, so it needs no script) listing what waits on the owner. The list is built on each page load from what the console already records. There is no new table or column, nothing is marked read, and an item goes once what caused it is dealt with.
- **Sources, in this order**, each in its own group with its count. Every item links to where it's acted on.
  1. **Approve before the deadline:** changes in `ChangeRequest.waiting` with an `approve_by` within the next 4 hours (proposed). `approve_by` is the console's approval window for the change's fleet-cmdb token (`APPROVABLE_FOR` after it was saved, and an hour before the token expires), not the token's own expiry. Each shows the time, "after which the token must be requested again", and links to the change. A waiting change whose `token_expired?` is true shows as a failure: "Token expired: request a new one". A change listed here isn't listed again under approvals.
  2. **Waiting for your approval:** the rest of `ChangeRequest.waiting`, oldest first: the change's title, its project, and when its plan was ready. Links to the change.
  3. **Apply failed: plan again:** failed changes with `plan_again?` true (`ChangeRequest.plan_again`): merged, or approved with a pull request, and then the apply failed. Only the merged ones are in `ChangeRequest.pending`; one approved with a pull request whose apply stopped around the merge isn't, but Plan again asks GitHub whether it merged and goes on, so it's listed too. Each shows the change's title, its project, its `failure` and when it failed, and links to the change, where Plan again is. It goes once the change is planned again (back to proposing) or ends.
  4. **Failed runs not yet superseded:** a run whose state is `failed` and which is the newest run of its `job_type` with the same `parameters` (so a later run of the same thing, whatever its outcome, supersedes it). A `restore` is superseded by any later restore of the same project and instance, whatever its database, target or time. It shows the run's title, `failure_text` and time, and links to the run's page. Left out:
     - runs whose `parameters` name a change (`change_request`) in `ChangeRequest.pending`, since the change's own item (approval, or Apply failed) covers them;
     - runs whose `parameters` name a change that isn't in `ChangeRequest.pending` (applied, rejected, or failed and not merged): the change has ended, or, if Plan again can still take it up, it's listed under Apply failed; the run would otherwise stay forever, since nothing reruns it with the same parameters;
     - runs whose `parameters` name an instance no longer in `Instance.current`, or whose project isn't one of `Projects.terraform`: nothing is left to act on;
     - the per-instance checks (`service_check`, `backup_check`, `size_check`, `restore_test`), whose results already show under Backups or Instances;
     - `integration_check` and `image_build`, whose failures already raise an `Alert` that mails the owner (see the open question).
  5. **Backups:** for each current instance with a backup policy on main (the same instances `Alerts::CheckJob#check_backups` reads), the latest `BackupCheck` status at warn or fail by `BackupsHelper::KINDS` (`waiting`, `problem`, `failed`), and a latest `restore_test` that failed. Each shows its summary and links to the instance's PostgreSQL tab, at its Backups card.
  6. **Instances needing attention:** `InstancesHelper#instance_rows` over `Instance.current`, rows where `attention?`, ordered as Instances orders them. Each shows its state when at warning or failure, and its chips. The rail has no Backups signal since owner, 2026-12-17: a Services chip leaves out its backup reason (`cause: :backups`), which is listed above, and shows its other reasons, if any (`service_summary`). A row needing attention for backups alone isn't repeated. Links to the tab of its first chip, or to the instance.
- **Badge:** the total, or none when it's zero. The summary's label says the number in words ("Needs you: 9 items").
- **Empty state:** "Nothing needs you", and what was checked: approvals, failed applies, failed runs waiting to be run again, backups and instances.
- **Accessibility:** each group is a `section` with `aria-labelledby` pointing at its `h3`; each warning or failure marker carries screen-reader text ("Warning:", "Failure:"). The panel's heading is an `h2` with `aria-labelledby` on the panel's region, and the panel sits in the header before `main`, so it's the only heading before the page's `h1`; it's only in the document while the bell is open (`<details>` keeps it out of the accessibility tree when closed).
- **Phone (under 760px):** the panel is a full-width sheet under the top bar over a dimmed page, scrolling with the page.
- **Scope of projects:** the bell is for every project: the operator is the owner, and the list says each item's project.

## Implementation notes

- A helper or a small PORO (`NeedsYou`) builds the groups. It needs one query for each source, whatever the number of items: `instance_signal_sources` already loads signals for many instances at once (INSTANCES-TABLE). For "newest of its kind", use `DISTINCT ON (job_type, parameters)` over failed runs, or a `NOT EXISTS` for a later run with the same job type and parameters.
- It runs on every signed-in page, so keep it cheap: no worker calls, no Terraform, no reads from GitHub or fleet-cmdb. If it gets slow, cache it per request, never across requests: it must stay "live". The instance signals are read once for Backups and Instances (`instance_rows(..., sources:)`), and sizes only as each filesystem's first and latest sample in the window (`SizeSample.disks_by_instance`), which is all the Disk signal needs; a partial index on failed runs (`job_type, id`) keeps the failed-runs read small.
- Pages that refresh live (Activity, Overview, a run's page) morph the top bar with them, so the bell follows. A morph would reset `open` on the bell's `<details>` (and the account menu's) to the server's markup, closing a panel the owner is reading. A small Stimulus controller (or a listener in `application.js`) handles `turbo:before-morph-attribute`: when the target is `.bell` or the account menu's `<details>` and `event.detail.attributeName` is `open`, it calls `event.preventDefault()`, so the open state stays as the owner left it while the list inside updates. As built, that controller (`top-menu`) also makes the two behave as menus: opening one closes the other, Escape closes it and returns focus to its summary, and a click outside closes it.
- Not included: `Alert` rows (integrations, images, filling disks), which mail the owner already. For the same reason, failed `integration_check` and `image_build` runs are skipped: each raises an `Alert`, and listing the run would duplicate it. Adding Alerts is a separate decision (open question below).
- `docs/requirements.md` changes with this issue: FR-S.6's top bar loses search and Help and gains the bell ("a top bar with the project picker (FR-S.7), the bell, which lists what needs you live, and the account menu"; PROJECT-PAGES then removes the picker); FR-1.4 adds "the bell lists what waits on the owner on every page: approvals and fleet-cmdb token deadlines, failed applies, failed runs not superseded, backup problems and instances needing attention".

## Edge cases

- **A failed run of a change that has since ended** (rejected, or failed before merging): left out, so it doesn't stay in the bell for good.
- **A pending change whose apply failed:** listed once, under Apply failed; its failed apply run isn't listed again under failed runs.
- **A change waiting with an expired token:** listed under the deadline group as a failure, linking to the change, where "Request a new token" is.
- **A run that failed and was retried with other parameters** (a plan of another project): not superseded; both show until each passes.
- **An instance gone from main** (`Instance.current` excludes it): its backup and attention items go too.
- **No backup policy anywhere:** the Backups group is left out, not shown empty.

## Open question

- Should open `Alert`s (integration failures, overdue image builds, a disk filling within 30 days) join the bell? They exist, and mail the owner. They weren't in the owner's list, so the mockup leaves them out. Until this is decided, failed `integration_check` and `image_build` runs are skipped too, since each already has an Alert; if Alerts join, they come in as Alerts (one item per open Alert), not as runs.

## Test notes

- Request specs: each source on and off; the token threshold; an expired token; a pending change whose apply failed (plan again), and its apply run not listed twice; a failed run of an ended change left out; integration and image runs left out; a superseded and an unsuperseded failed run; a check job type left out; a Backups-only instance not repeated; the empty state; the badge count; a constant query count with 1 and with 20 instances.
- A system spec: open the bell on a page that refreshes live (Activity), trigger a refresh, and the bell is still open with the new list; the same for the account menu.
- Screenshots at 1400 and 390 pixels, open and empty, for the owner's approval.
