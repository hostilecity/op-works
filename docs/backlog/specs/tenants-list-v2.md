# TENANTS-LIST-V2: the Tenants list, redrawn

Implementation details for the GitHub issue with this key. Requirements: FR-S.7, FR-6.7, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

## Approved

The owner approved the redrawn list on 2026-12-23: "Tenant screen looks great". Mockup: [`tenants-v2.html`](../../mockups/console/tenants-v2.html), which supersedes `tenants.html`. **The Overview he asked about in the same message isn't part of this.**

## A row

| Part | What it says |
|---|---|
| Tenant | A tile for its posture (globe, shield, lock), its name, posture and /28 |
| Instances | How many, and 13 blocks: running, off, free. Under them how many are off, and their names, three at most |
| Reserved | vCPU, memory and disk of its instances, or "Nothing yet" |
| Public addresses | The first, and how many more, or "None" |
| Status | One, the most pressing |

The row opens the tenant. An address opens itself. On a phone each row is a card, with the status under the name.

- **The blocks have words too,** for a screen reader: colour alone says nothing.
- **A legacy tenant** is a row like any other, with its Legacy tag. It has no /28, so no blocks.

## Above the list

How many instances and networks there are; Create tenant; a search by tenant, instance or address; All, Public, Protected and Private; Needs attention. Each has its count.

## What leaves the list

- **Instances to move.** Each instance's own page says where it is and moves it.
- **Room left** goes to Create tenant, where it decides something.
- The help text.

## Acceptance criteria

- The built screen matches the mockup at 1400 and 390 px.
- No tenant, a tenant with no instance, and an instance no plan has read each look right.
- Nothing new is polled or stored, and the number of queries doesn't grow with the tenants.
