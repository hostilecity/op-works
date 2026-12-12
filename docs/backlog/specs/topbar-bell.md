# TOPBAR-BELL: a top bar without search or Help, and a bell for what needs you

Implementation details for the GitHub issue with this key. Requirements: FR-1.4 (what is waiting for approval), FR-S.6 (the top bar). Mockups: `docs/mockups/console/topbar-bell.html` (open), `topbar-bell-empty.html` (nothing waiting), and the closed bell on every PROJECT-PAGES mockup, with `topbar.css`. The owner decided this on 2026-12-12.

## Scope

- **The top bar** (`app/views/shared/_top_bar.html.erb`) keeps the logo link and the account menu, and loses:
  - the search box, which was never built (a disabled input);
  - the Help button, which did nothing;
  - the `help` and `search` icons in `ApplicationHelper::ICONS`, once nothing uses them.

  The project chooser goes with PROJECT-PAGES, which replaces it; until then it stays as it is.
- **The bell** becomes "what needs you, live": a count badge and a disclosure (`<details>`, like the account menu, so it needs no script) listing what waits on the owner. The list is built on each page load from what the console already records. There is no new table or column, nothing is marked read, and an item goes once what caused it is dealt with.
- **Sources, in this order**, each in its own group with its count. Every item links to where it's acted on.
  1. **Approve before the token expires:** changes in `ChangeRequest.waiting` with an `approve_by` within the next 4 hours (proposed). Each shows the time, and links to the change. A waiting change whose `token_expired?` is true shows as a failure: "Token expired: request a new one". A change listed here isn't listed again under approvals.
  2. **Waiting for your approval:** the rest of `ChangeRequest.waiting`, oldest first: the change's title, its project, and when its plan was ready. Links to the change.
  3. **Failed runs not yet superseded:** a run whose state is `failed` and which is the newest run of its `job_type` with the same `parameters` (so a later run of the same thing, whatever its outcome, supersedes it). It shows the run's title, `failure_text` and time, and links to the run's page. Left out:
     - runs whose `parameters` name a change (`change_request`) that is still open, since the change's own item covers them;
     - the per-instance checks (`service_check`, `backup_check`, `size_check`, `restore_test`), whose results already show under Backups or Instances.
  4. **Backups:** for each current instance with a backup policy on main (the same instances `Alerts::CheckJob#check_backups` reads), the latest `BackupCheck` status at warn or fail by `BackupsHelper::KINDS` (`waiting`, `problem`, `failed`), and a latest `restore_test` that failed. Each shows its summary and links to the instance's Backups tab.
  5. **Instances needing attention:** `InstancesHelper#instance_rows` over `Instance.current`, rows where `attention?`, ordered as Instances orders them. Each shows its chips except Backups, which is listed above. A row whose only chip is Backups isn't repeated. Links to the tab of its first chip, or to the instance.
- **Badge:** the total, or none when it's zero. The summary's label says the number in words ("Needs you: 9 items").
- **Empty state:** "Nothing needs you", and what was checked: approvals, failed runs, backups and instances.
- **Phone (under 760px):** the panel is a full-width sheet under the top bar over a dimmed page, scrolling with the page.
- **Scope of projects:** the bell is for every project: the operator is the owner, and the list says each item's project.

## Implementation notes

- A helper or a small PORO (`NeedsYou`) builds the groups. It needs one query for each source, whatever the number of items: `instance_signal_sources` already loads signals for many instances at once (INSTANCES-TABLE). For "newest of its kind", use `DISTINCT ON (job_type, parameters)` over failed runs, or a `NOT EXISTS` for a later run with the same job type and parameters.
- It runs on every signed-in page, so keep it cheap: no worker calls, no Terraform, no reads from GitHub or fleet-cmdb. If it gets slow, cache it per request, never across requests: it must stay "live".
- Pages that refresh live (Activity, Overview, a run's page) morph the top bar with them, so the bell follows.
- Not included: `Alert` rows (integrations, images, filling disks), which mail the owner already. Adding them is a separate decision (open question below).

## Edge cases

- **A change waiting with an expired token:** listed under the token group as a failure, linking to the change, where "Request a new token" is.
- **A run that failed and was retried with other parameters** (a plan of another project): not superseded; both show until each passes.
- **An instance gone from main** (`Instance.current` excludes it): its backup and attention items go too.
- **No backup policy anywhere:** the Backups group is left out, not shown empty.

## Open question

- Should open `Alert`s (integration failures, overdue image builds, a disk filling within 30 days) join the bell? They exist, and mail the owner. They weren't in the owner's list, so the mockup leaves them out.

## Test notes

- Request specs: each source on and off; the token threshold; an expired token; a superseded and an unsuperseded failed run; a check job type left out; a Backups-only instance not repeated; the empty state; the badge count; a constant query count with 1 and with 20 instances.
- Screenshots at 1400 and 390 pixels, open and empty, for the owner's approval.
