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
