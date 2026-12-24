# OVERVIEW-V2: the Overview, redrawn

Implementation details for the GitHub issue with this key. Requirements: FR-1.4, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

## Approved

The owner approved it on 2026-12-23: "Yeah it's great". Mockups: [`overview-v2.html`](../../mockups/console/overview-v2.html), with [nothing to do](../../mockups/console/overview-v2-clear.html), [two things](../../mockups/console/overview-v2-two.html) and [more than eight](../../mockups/console/overview-v2-many.html). They supersede `overview.html`.

On the way there he decided:

- **The network shows only the three postures, the tenants and the connections between them.** Not the internet, tunnels or outbound rules to aliases.
- **There is no Backups panel.** A backup that failed is one of the things that need him.
- **Up to eight things show, in two columns of short rows.**

## What needs him

- The heading is "8 things need you", or one line saying that everything is running well. It never says so while something hasn't been checked.
- Failures come first, then approvals, then what can wait. Things of the same kind share a row: "3 instances need a restart".
- Eight rows show, then Show more; four on a phone.
- The bell counts the same things, from the same source.

## Your network

- A lane each for Public, Protected and Private. One without tenants stays, and says "No tenants".
- A tenant is a card: its name, its 13 places as on [Tenants](tenants-list-v2.md) and its first instances.
- One line joins a pair of tenants, with its ports: "443", "443, 5432" or "3 ports". It comes from the inbound rules on main. The arrow points at the one that is reached.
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
