# NEW-LOOK: one look for every list and page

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

He approved two pages more the same day, the ones behind a row: "mockups approved". The tabs that aren't drawn were his too: "build all the new screens, including best effort on all the tabbed content you havent drawn yet".

| Page | Mockup | Replaces |
|---|---|---|
| A tenant | [`tenant-page-v3.html`](../../mockups/console/tenant-page-v3.html) | `tenant.html`, `tenant-activity.html` |
| An instance | [`instance-page-v3.html`](../../mockups/console/instance-page-v3.html) | `instance.html`, `instance-v2-overview.html` |

Agreed with him too:

- **Instances has no Agent column.** The fleet agent shows only as a status, when something is wrong with it.
- **Disks shows each disk's use as a bar,** red when it is nearly full, with Grow on the row that needs it.

## Where the console and the drawings differ

- **Nothing is lost.** An action, filter, sort or link that a screen has today and the drawing doesn't show moves to the row's menu, a column's heading or the page behind the row.
- **Activity keeps its Audit log tab,** beside the two drawn.
- **What the console doesn't know is left out,** such as since when an instance is off.
- **The status words in the drawings are examples.** The bell and Tenants have the real ones.
- **Without JavaScript** the filter row has a Filter button.
- **The rows of Tenants, Instances, Disks and Images have no tile,** nor do Images' cards. The owner took them off on 2026-12-26: "redundant". Activity and Settings keep theirs.

## Instances, as built

**The status** is the first of these that is true, and leads to where it is acted on. Tenants and Instances share its words (`RowStatus`), and the words for what is wrong with an instance are the bell's.

1. A change of it that didn't finish, then what failed: a check, a backup, its disk, its fleet agent.
2. A change to approve.
3. Rebooting, Being created, or Change under way.
4. A warning, then "Last read 9 days ago" from three days on.
5. Not read yet, Off, or Healthy.

- Under it is what more to say, "off" for an instance that is off too, whatever the status is (owner, 2026-12-26), and "2 more" when more is wrong. All of it is on the instance's page. Suspended, or a state nobody knows, comes before another warning.
- **The Needs attention and Update available filters** are gone (owner, 2026-12-30). The bell and Overview still link to the instances that need a look (1, 2 and 4), and Images to those on an older image: Clear ends that. An instance that is off isn't among the first: Off shows it.
- **Sorting** is on the heads: Instance, Size and Status, which is the order without a choice, the most pressing first.
- **The row's menu** has Reboot, Resize, Services and Retire, as before.
- Its lock, and Maintenance, are beside its name and tenant.
- **Beside the menu there is less room.** From 1300 px down the system goes, from 1160 px the size, and from 960 px rows are compact ([lists-phone.md](lists-phone.md)); the other lists' are cards.
- Its DNS name is on its page and on the address, on hover. When it was read is on its page.

## Disks, as built

- **Nearly full** is what the bell and an instance's status call it: 80% used or more, or full within 30 days, measured in the last three days. Its bar is red, it has Grow, and it comes first. The bell's "See them" leads to just these.
- **Full by** is a day when that is soon, else a month, or "Not soon" past a year. Under a week of readings there is nothing to go by, so it says nothing.
- **A row** opens its instance's Disks tab. Its menu has Grow and Detach, which open there, where a reason is said when they can't be done. An unattached volume has Attach, with Grow and Delete in its menu. While a change of a disk is open, "See change" takes the place of both.
- **The size** is beside System or Volume, as the bar's is the filesystem's, which is smaller.
- **The filters** are System and Volumes, an instance, Nearly full and Not attached. `?show=attached`, from before, still works.
- **Holds** is the services that keep data on the disk. The column is left out when nothing listed holds any.
- **Beside the menu there is less room.** From 1360 px down what it holds goes, from 1160 px when it is full, and from 960 px rows are cards, which say when only if that is soon.

## A tenant's page, as built

- **The banner** is its row's status on Tenants. What its setup waits for is a card with the form for it, in the banner's place.
- **Connections** comes from the rules on main and is the Overview's map for one tenant. It adds the internet where a port forward lets it in, the web that a public tenant reaches, and one line for its rules to aliases.
- **Room** is the places it uses, what its instances reserve and its public addresses. A tenant that is being made has neither card.
- **A legacy tenant** has why it takes no instances in place of Connections, and Move instances out in place of Request instance.
- **Access** has a row per rule: who or what, the ports, its note, one status and its menu. A rule being added, edited or removed says so, with its change, and so does each port. What a posture has built in comes last and quieter. Notes have no column where no rule has one. A change that waits for him is said once, by the page's banner.
- **On a phone** both cards are on the Instances tab only, unless they say why the header's button is off.

## An instance's page, as built

- **The banner** is its row's status on Instances, and what only the bell has: it is off, its database isn't copied anywhere, or a restore test failed.
- **Backups** shows 14 nights from the console's own backup checks. None is ever deleted, so they go back to the instance's first. A night with nothing recorded is grey, and words say so. It is never green for want of news.
- **Each row of Health** opens its tab or its detail. The differences found in vSphere have a card under it, only while there are some.
- **Without JavaScript** the address has no copy button.

## Order

1. The shared parts, with Tenants moved onto them and looking the same.
2. Instances, then Disks.
3. Images, Activity and Settings.
4. An instance's page and its tabs, then a tenant's page, then Create tenant and Request instance.

## Acceptance criteria

- The built screens match the mockups at 1400 and 390 px, and work from 320 to 2000 px.
- They work without JavaScript, and a live refresh keeps the filters and the scroll.
- Nothing new is polled, and the number of queries doesn't grow with the rows.
