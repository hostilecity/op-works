# OVERVIEW-V2: the Overview, redrawn

Implementation details for the GitHub issue with this key. Requirements: FR-1.4, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

**Changed by [OVERVIEW-STRIP](overview-strip.md) (2026-12-31):** the title is "Overview", and what needs him is one strip that opens to the rest, not a counted heading over a box of rows. What counts, its order and its words stay.

## Approved

The owner approved it on 2026-12-23: "Yeah it's great". Mockups: [`overview-v2.html`](../../mockups/console/overview-v2.html), with [nothing to do](../../mockups/console/overview-v2-clear.html), [two things](../../mockups/console/overview-v2-two.html) and [more than eight](../../mockups/console/overview-v2-many.html). They supersede `overview.html`.

On the way there he decided:

- **There is no Backups panel.** A backup that failed is one of the things that need him.
- **Up to eight things show, in two columns of short rows.**
- **The page is white,** as every screen is (2026-12-24, after the first build had it grey).

## What needs him

- The heading is "8 things need you", or one line saying that everything is running well. It never says so while something hasn't been checked.
- Failures come first, then approvals, then what can wait. Things of the same kind share a row: "3 instances need a restart".
- Eight rows show, then Show more; four on a phone.
- The bell counts the same things, from the same source.

## Your network

Dropped by the owner on 2026-12-29: "it's not useful, we can brainstorm other content to show in overview another time". The mockups still show it. Who a tenant is connected to is on [its own page](../../mockups/console/tenant-page-v3.html). What takes its place isn't decided.

## Capacity and Activity

- Capacity shows what is reserved of the host's CPU, memory and disk, with a mark at 80%.
- Activity shows the newest changes.

## Acceptance criteria

- The built page matches the mockups at 1400 and 390 px, without the network.
- Nothing new is polled, and the number of queries doesn't grow with the tenants.

## As built

**What needs him** is the bell's own list (`NeedsYouHelper`), in another order. An instance used to be one item in the bell with everything wrong with it; now each trouble is one, and several instances with the same trouble share it, so that both count the same.

| First: failures | Then | Last: what can wait |
|---|---|---|
| A change that stopped | A change to approve | A step of a tenant only he can take: an interface to assign or unassign, a deletion to continue, a setup that stopped |
| A run that failed and wasn't run again; failed drift checks of several tenants are one | | A database with no backup, or none yet |
| Backups: a problem, a failed check, a failed restore test | | An instance suspended, not created, not in git, in an unknown state or changed outside the console |
| An instance that is off | | A disk past 80%; an instance no plan has read for three days |
| A disk about to fill | | Services edited by hand or out of step |
| Services that couldn't be checked; a fleet agent offline | | A fleet agent that hasn't reported lately |

- **"3 instances need a restart" isn't built.** Nothing records that an instance needs one.
- **Everything is running well** needs a worker that is there, and for each instance a plan, every disk and volume measured and, where it has any, a services check and a backup check, all of the last three days. No integration's connection test, image build or check of an instance may have failed the last time either. What is missing is said under the heading, whatever the count.
- **A tenant that isn't ready yet**, as Tenants says it, is a thing too.
- **A change that can be planned again** leads to that change, never to clearing its tenant.
- **Room for more instances** isn't said: no size is the default one, so there is nothing honest to count in.
