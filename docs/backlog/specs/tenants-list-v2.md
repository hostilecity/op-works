# TENANTS-LIST-V2: the Tenants list, redrawn

Implementation details for the GitHub issue with this key. Requirements: FR-S.7, FR-6.7, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

## Approved

The owner approved the redrawn list on 2026-12-23: "Tenant screen looks great". Mockup: [`tenants-v2.html`](../../mockups/console/tenants-v2.html), which supersedes `tenants.html`. **The Overview he asked about in the same message isn't part of this.** On 2026-12-24 he made its background white, "to be consistent with other screens", here and on the Overview.

## A row

| Part | What it says |
|---|---|
| Tenant | Its name, posture and /28. The drawing's tile went on 2026-12-26 (owner) |
| Instances | How many, and 13 blocks: running, off, free. Under them how many are off, and their names, three at most |
| Reserved | vCPU, memory and disk of its instances, or "Nothing yet" |
| Public addresses | The first, and how many more, or "None" |
| Status | One, the most pressing |

The row opens the tenant. An address opens itself, where the row shows it. On a phone the rows are compact ([lists-phone.md](lists-phone.md)).

- **The blocks have words too,** for a screen reader: colour alone says nothing.
- **A legacy tenant** is a row like any other, with its Legacy tag. It has no /28, so no blocks.

## Above the list

How many instances and networks there are; Create tenant; a search by tenant, instance or address; All, Public, Protected and Private, each with its count. The Needs attention filter it had is gone (owner, 2026-12-30).

## What leaves the list

- **Instances to move.** Each instance's own page says where it is and moves it.
- **Room left** goes to Create tenant, where it decides something.
- The help text.

## As built

**The status** is the first of these that is true. It leads to where it is acted on.

1. A change that didn't finish, then a failed interface assignment (Try again), then an instance's failure, as Instances shows it.
2. A change to approve, then a step of the tenant's own that goes on only once the owner takes it, as its page offers it: an interface to assign or unassign, a deletion to continue, a setup that stopped.
3. Setting up, or Deleting.
4. Not ready yet, then an instance's warning, then an instance last read three days ago or more ("Last read 9 days ago"), then two places left or fewer.
5. Not read yet, All off, Ready (no instance), or Healthy. An empty legacy tenant says that it can be deleted.

The filter it had, Needs attention, showed 1, 2 and 4. **An instance that is off isn't a failure here:** its block and "1 off" say so, as drawn.

- **Places** count what `Tenant#vm_count` counts, so an instance that is requested or moving here takes one, "on the way", and so does one that a legacy tenant of the same name still has on this network.
- **Public addresses** are the hostnames in the services files. A tunnel's belong to the tenant of the instance they lead to, not to the tunnel's.
- **Setting up** has no time: nothing records how long one takes.
- **When a tenant can't be created now,** a short reason takes the button's place and leads to Create tenant, which says it in full.
- **Show deleted** stays, under the list, when a legacy tenant was deleted: nothing else leads to those pages.
- **An instance never read** claims nothing, but a failed check of it still counts.
- **Below 1400 px** the mockup's columns don't fit beside the menu. They sit closer together, and from 1360 px down what is reserved goes, from 1100 px the addresses, and from 960 px rows are cards.
- **An empty legacy network** can be retired in OPNsense: a legacy tenant's own page says so once it has no instance.

## Acceptance criteria

- The built screen matches the mockup at 1400 and 390 px.
- No tenant, a tenant with no instance, and an instance no plan has read each look right.
- Nothing new is polled or stored, and the number of queries doesn't grow with the tenants.
