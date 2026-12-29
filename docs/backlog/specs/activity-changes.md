# ACTIVITY-CHANGES: Activity lists changes first

**Since NEW-LOOK (owner, 2026-12-24)** Other activity is called Checks and backups, both lists are grouped by day with segments for what matters most, and the audit log has the same look. [`new-look.md`](new-look.md) has it.

Implementation details for the GitHub issue with this key. Requirements: FR-1.4, FR-S.6. After [CHANGE-STEPS](change-steps.md). The owner's decision (owner, 2026-12-21): the change is the story, runs are its steps. The screens follow the [Screen principles](../../mockups/README.md) (owner, 2026-12-21). Mockups: `activity-v2.html`, `activity-v2-other.html`, `run-v2.html`.

## Activity

- **Changes** is the first tab: title, tenant, one status, who requested it and when, newest first, 50 a page as runs are today. The status is Needs you, the current step, what went wrong, or Done, Rejected, Replaced, Not done.
- **Other activity** is the second: runs that belong to no change. Its **Show** select offers "Not part of a change" and "Every run", which is today's list, changes' runs included.
- **Audit log** stays third.
- **Filters** stay Tenant, Type, Instance and Status, in the address, with Clear when one is set. An unknown value is ignored; an unknown tenant is refused, as today. On Changes, Type is instances, disks, services, access or tenants. On Other activity it is each job type in plain words.
- **Old addresses** with a job type or a run state open Other activity with "Every run".
- **Instance** on Other activity keeps its meaning: runs naming it, and its root's plans.
- The foot of Changes links to Other activity with today's count and failures.
- Both tabs refresh live, as today. Empty: "No changes yet", or "Nothing matches these filters" with Clear.

## Runs that belong to no change

| Job type | Title | Started by |
|---|---|---|
| `plan` | Checked for drift in app | Schedule, hourly; Refresh; after an apply |
| `service_check` | Checked services on db-1 | Schedule, daily; Check now; after an apply |
| `backup_check` | Checked backups on db-1 | Schedule, daily; Check now; after Back up now |
| `restore_test` | Restored a test copy of db-1's backup | Schedule, weekly; by hand |
| `backup_now` | Backed up db-1 | By hand |
| `restore` | Restored a database on db-1 | By hand |
| `postgres_maintenance`, `postgres_upgrade` | Maintained, or updated, PostgreSQL on db-1 | By hand |
| `size_check` | Measured disks on db-1 | Schedule, daily |
| `alias_sync` | Read the firewall's aliases | Schedule, daily; by hand |
| `repository_read` | Read GitHub's repositories | By hand |
| `integration_check` | Tested the ESXi host connection | By hand |
| `image_build` | Built an image, Debian 13 | Schedule, weekly; by hand |
| `pull_reconcile` | Cleaned up closed changes | Schedule, hourly |
| `runner_restart` | Restarted the runner on ci-1 | By hand |
| `services_restart` | Restarted containers on app-1 | By hand. After a move it's that change's step |
| `volumes` | Set up volumes on db-1 | Grow filesystem on Disks, Retry, or a refresh that sees it running. After a change it's that change's step |
| `runner_read`, `tunnel_read`, `postgres_read` | Read the runner on ci-1, and so on | Schedule: listed only when failed, as today (`Run.listed`). Refresh: listed |

A failed one reads "Couldn't …". `tenant_assign` and `tenant_unassign` belong to their tenant's change; one started again from the tenant's page joins it. `fleet_preregister` is history, under Every run.

## A run's own page

Title, status, who or what started it, when and how long; the result; a retry where there is one today; the log, live, open; and Technical details, closed.

| On today's run page | In the new page |
|---|---|
| Title, number, root | Headline, breadcrumb, tenant |
| State, started, finished, took | Status, and the line under the headline; queued time in Technical details |
| Failure and exit status | The reason under the status; exit status in Technical details |
| Summary | Result, word for word when it has no plainer form |
| Restart and volumes Retry, with their confirmations | Unchanged, beside the result |
| Log, and the count of earlier lines | Unchanged |
| Job type, parameters, secrets by name, commit, worker | Technical details |
| Its change's state and failure, and the way back | "Part of Grow volume data on db-1", linked, with the change's status |

A change's run keeps this page and its address. It's reached from Technical details, Every run and old links.

## Elsewhere

- **Bell:** the same sources and order, and every change that needs attention (owner, 2026-12-22). Changes use the page's titles. "Apply failed: plan again" becomes "Needs attention", with Try again or Resume. "Failed runs" becomes "Other activity that failed", with the titles above.
- **A failed follow-up run** (`volumes`, `services_restart`) shows in the bell today as a failed run. Once it's a change's step, it's the change's item instead. A failed `service_install` or `fleet_retire` is its change's item too (owner, 2026-12-22).
- **Overview:** Waiting for you is unchanged, with the new titles. Recent activity lists changes.
- **A tenant's Activity tab:** its changes with the same statuses, and its other activity under them, each linking to Activity filtered to the tenant.
- **Alert emails** don't change: none links to a change or a run.

## As built

- **One source for a status.** Every list takes it from `ChangePage`, the change's own page. A list reads the steps only of the changes whose steps can decide it (`ChangeSteps.undecided`: a run that follows one hasn't succeeded, say), so finished changes cost no queries each. The change pages' specs check, for every state they show, that the list and the Status filter say the same.
- **In a list** a status is the current step ("Installing web-2's services"), what went wrong in the page's own headline ("Couldn't grow the filesystem"), or the page's status. The Status filter's groups are Needs you, In progress, Needs attention, Done and Not done, which holds Rejected, Replaced, Undone, Not finished and History.
- **Type:** growing a system disk is under Disks, and Cloudflare Access and allow lists are under Access.
- **Belongs to a change:** a run that names one, is recorded as a step of one, or assigns or unassigns the interface of a tenant whose change recorded that step. A tenant's run from before steps were recorded stays under Other activity, as no change shows it. A retry started from a run's or an instance's page is a run of its own there; the change's page counts it.
- **Started by** says Schedule only for the types the console starts on nothing but a schedule. The others say Automatic, since a run doesn't record whether the hourly schedule or an apply started it.
- **Old addresses:** `/activity` with a job type or a run's state goes to `/activity/other` with Every run and the same filters. A tenant or an instance alone stays on Changes, which has both filters.
- **The bell has every change that needs attention** (owner, 2026-12-22): exactly those under Activity's Needs attention, each change once, a failed services install, a host not retired in fleet-cmdb, a follow-up that never started and a rebuild's volumes included. An item goes once its page says it is settled. Nothing in the bell means nothing needs the owner.
- **No failed run is lost:** each change that needs attention is listed once, and a failed run nobody ran again since that is no such change's is listed once, under Other activity that failed. Two changes that wait for the same run each have their item. A run is no change's when it came after its change's step was done or its instance was rebuilt. A tenant waiting for its interface has one item, its own.
- **A restart of containers is over** once main's services of the instance are recorded without Docker, an empty list included.
- **A retired instance's own row,** listed until the next plan, isn't its name being in use, so its host can be tried again at once.
- **What came after a change** is read once for a whole list (`ChangeHistory`), so a page, the Status filter and the bell take the same number of queries however many changes there are.
- **Differs from the mockups:** times say UTC; the connection test is named as Settings names it ("Tested the ESXi host connection"); a drift check shows Terraform's counts ("0 to add, 2 to change, 0 to destroy"). "Waiting for db-1" is under In progress in the Status filter.
- **A failed run's page** has Try again in place of Retry, as the change's page. Its confirmations are as they were.

## Answered

- **(owner, 2026-12-21)** FR-1.4 is amended: Activity lists changes, and every run stays reachable under Other activity.

Proposed by the design, approved with the mockups (2026-12-21):

- **The second tab is Other activity.** "Background" would be wrong for a restore someone started.
- ~~What the bell covers stays as it is here.~~ **(owner, 2026-12-22)** The bell shows every failure that needs the owner: a failed `service_install` and `fleet_retire`, a follow-up that never started and a rebuild's volumes too.

## Open

- **A host in fleet-cmdb the console refuses to try again** (its name is in use again, or the fleet agent was installed again or its instance is gone) stays Needs attention, as [CHANGE-PAGE](change-page.md)'s table says, and in the bell. The owner retires it in fleet-cmdb by hand, but nothing in the console can say so, so its item never goes. Whether it should, and how, is the owner's to decide.
