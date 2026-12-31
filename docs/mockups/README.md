# Mockups

Static HTML designs, reviewed and approved by the owner before the matching console views are built ([`AGENTS.md`](../../AGENTS.md)).

- `console/` covers the Homelab Cloud console ([`requirements.md`](../requirements.md), FR-S.6): overview, instances, request a VM, plan and approval, images, services and backups. Open `console/index.html` in a browser for the screen list and the open design questions. No server, no JavaScript and no external requests; the font is Roboto if installed, else Arial. The owner approved every screen on 2026-11-25; the index records the decisions and the design questions still open.

Mockups use sample data. Yellow dashed boxes are review notes, not part of the design. The screens were first drawn on a Claude design canvas and exported here; this folder is now the copy that counts.

## Screen principles (owner, 2026-12-21)

For every new or changed screen, so the console feels like a product, not a process:

- **One line and one button per setting.** Its state on the left, its action on the right.
- **Detail lives in the dialog** the button opens, and shows only what applies to this instance.
- **Outcomes, not mechanics.** No "pull request", "plan", "apply", file paths, ADR numbers or numbered steps. The change page and Activity keep the full audit trail.
- **Progress is one status line** with a link ("Rebuilding… backing up"). A failure is one plain sentence with Retry.
- **When something can't be done**, a short reason takes the button's place.
- **Never hide what someone needs to decide safely:** data loss, downtime, an address or access change. Say it in the dialog, briefly. Confirmations and approvals stay.

First used in [`settings-tab.html`](console/settings-tab.html).

### Settled once for every page (2026-12-27)

From the analysis of every page that the owner asked for. He approved the fixes that follow these; the wording is ours ([UX-CONSISTENCY](../backlog/specs/ux-consistency.md)).

- **Work under way:** one line under the header of what it is about: what, for how long, why it waits, and Details. The same for changes, reboots, backups and moves.
- **A button that reads or checks** says that it is working, and is off until it ends.
- **A dialog that does something:** its button is the outcome's verb. Its foot says "Needs approval", or nothing when it acts at once, and holds both buttons. Red only when something is lost.
- **What can't be done now:** a short reason in the button's place, linked to where it is put right. Never a refusal after the press, a dialog that can't be sent or a faded button.
- **Once it ends:** what is done links to the thing. What failed stays in the bell until it is dealt with, whichever step it failed at.

## The shared look (owner, 2026-12-24)

Every list has the look of [`tenants-v2.html`](console/tenants-v2.html), on a white page. The css is `tenants-v2.css`, with `new-look.css` for what the other lists add.

- **Header.** The screen's name at 28 px, one line of facts under it, its actions on the right. Tabs, when there are any, go under it.
- **Filter row.** Search, then the main choice with its counts, then the other filters, then Needs attention. Nothing that isn't a filter.
- **Rows.** The name with one line under it, a few facts, one status. The row opens its page. An action shows only on the row that needs it; the rest are in its menu.
- **Tiles.** Activity and Settings have one on each row, and so do a tenant's and an instance's own pages. Tenants, Instances, Disks and Images don't, as there it only repeats the row's words (owner, 2026-12-26); their drawings still show it. Green: it works. Blue: it is on its way, or in ordinary use. Red: it failed or is nearly full. Grey: it is off or no longer used. A tenant's tile has its network's colour. Words always say it too.
- **One status.** The most urgent, in the same words as the bell and Tenants, leading to where it is acted on.
- **On a phone** each row is a card, with its status under the name; Tenants' and Instances' are compact rows (`console/lists-phone-b-*.html`).

The page behind a row, as [`tenant-page-v3.html`](console/tenant-page-v3.html) and [`instance-page-v3.html`](console/instance-page-v3.html) draw it (owner, 2026-12-24), with `new-look-pages.css`:

- **Header.** The way back, a large tile, the name, one line of where it is, its actions, and a menu for the rest.
- **One banner,** the most urgent thing that needs him, leading to where it is acted on.
- **What it is at a glance** in cards, then tabs. A tab says how many things on it need him.
- **Settings** is the last tab. What removes the thing is apart, at its foot.

First used in [`instances-v3.html`](console/instances-v3.html), [`disks-v3.html`](console/disks-v3.html), [`images-v3.html`](console/images-v3.html), [`activity-v3.html`](console/activity-v3.html) and [`settings-v3.html`](console/settings-v3.html).
