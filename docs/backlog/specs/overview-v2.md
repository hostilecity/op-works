# OVERVIEW-V2: the Overview, redrawn

Implementation details for the GitHub issue with this key. Requirements: FR-1.4, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

## Approved

The owner approved it on 2026-12-23: "Yeah it's great". Mockups: [`overview-v2.html`](../../mockups/console/overview-v2.html), with [nothing to do](../../mockups/console/overview-v2-clear.html), [two things](../../mockups/console/overview-v2-two.html) and [more than eight](../../mockups/console/overview-v2-many.html). They supersede `overview.html`.

On the way there he decided:

- **The network shows only the three postures, the tenants and the connections between them.** Not the internet, tunnels or outbound rules to aliases.
- **There is no Backups panel.** A backup that failed is one of the things that need him.
- **Up to eight things show, in two columns of short rows.**
- **The page is white,** as every screen is (2026-12-24, after the first build had it grey).

## What needs him

- The heading is "8 things need you", or one line saying that everything is running well. It never says so while something hasn't been checked.
- Failures come first, then approvals, then what can wait. Things of the same kind share a row: "3 instances need a restart".
- Eight rows show, then Show more; four on a phone.
- The bell counts the same things, from the same source.

## Your network

- A lane each for Public, Protected and Private. One without tenants stays, and says "No tenants".
- A tenant is a card: its name, its 13 places as on [Tenants](tenants-list-v2.md) and its first instances.
- One line joins a pair of tenants, with its ports: "443", "443, 5432" or "3 ports". Two that reach each other on different ports say which way each goes: "→5432 ←443". It comes from the inbound rules on main. The arrow points at the one that is reached.
- Instances still on a legacy network are one card, Legacy, in that network's lane.
- Pointing at a tenant, or reaching it with Tab, marks its lines.
- On a phone there are no lines. Each card says "Reaches payments on 5432" or "Reached by shop on 5432". A screen reader gets the same words on any screen.

## Capacity and Activity

- Capacity shows what is reserved of the host's CPU, memory and disk, with a mark at 80%.
- Activity shows the newest changes.

## Acceptance criteria

- The built page matches the mockups at 1400 and 390 px.
- No line crosses a card, whatever the tenants and rules.
- It reads well with 6, 15 and 30 tenants, as lines or as cards.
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

**The network** (`NetworkMap`, `NetworkMap::Drawing`) is laid out on the server, as SVG.

- A line goes within a gutter, down between two cards of a lane, or across Protected in the gap under a row, so it can't cross a card. Lines may cross each other.
- Rows are swapped while that shortens the lines, so tenants that reach each other come to be near.
- It becomes cards, each with its words, past six rows in a lane, when a line's ports have no room, or when the page is narrower than 1200 px beside the menu.
- A tenant's card follows from [the Tenants list](tenants-list-v2.md): the same 13 places, posture icons and words.
- A rule from an instance on a legacy network, or from the network itself, comes from Legacy. So does access to an instance there, from its own access file.
