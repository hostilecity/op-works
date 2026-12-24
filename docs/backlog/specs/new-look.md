# NEW-LOOK: one look for every list

Implementation details for the GitHub issue with this key. Requirements: FR-S.6, FR-1.2, FR-1.4, FR-7.1, FR-3.1. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21) and [the shared look](../../mockups/README.md#the-shared-look-owner-2026-12-24).

## Approved

The owner asked for it on 2026-12-24: Tenants on a white page, and its look on Disks, Images, Instances, Settings and Activity, "a consistent look and feel, starting with the header". He approved the drawings the same day: "approved, make it happen".

| Screen | Mockup | Replaces |
|---|---|---|
| Instances | [`instances-v3.html`](../../mockups/console/instances-v3.html) | `instances-v2.html` |
| Disks | [`disks-v3.html`](../../mockups/console/disks-v3.html) | `disks.html`, the list |
| Images | [`images-v3.html`](../../mockups/console/images-v3.html) | `images.html`, the list |
| Activity | [`activity-v3.html`](../../mockups/console/activity-v3.html) | `activity-v2.html` |
| Settings | [`settings-v3.html`](../../mockups/console/settings-v3.html) | `integrations.html`, the list |

Agreed with him too:

- **Instances has no Agent column.** The fleet agent shows only as a status, when something is wrong with it.
- **Disks shows each disk's use as a bar,** red when it is nearly full, with Grow on the row that needs it.

## Where the console and the drawings differ

- **Nothing is lost.** An action, filter, sort or link that a screen has today and the drawing doesn't show moves to the row's menu, a column's heading or the page behind the row.
- **Activity keeps its Audit log tab,** beside the two drawn.
- **What the console doesn't know is left out,** such as since when an instance is off.
- **The status words in the drawings are examples.** The bell and Tenants have the real ones.
- **Without JavaScript** the filter row has a Filter button.

## Order

1. The shared parts, with Tenants moved onto them and looking the same.
2. Instances, then Disks.
3. Images, Activity and Settings.

## Acceptance criteria

- The built screens match the mockups at 1400 and 390 px, and work from 320 to 2000 px.
- They work without JavaScript, and a live refresh keeps the filters and the scroll.
- Nothing new is polled, and the number of queries doesn't grow with the rows.
