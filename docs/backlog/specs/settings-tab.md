# SETTINGS-TAB: one line and one button per setting

Implementation details for the GitHub issue with this key. Requirements: FR-2.3, FR-7.2, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

**Laid out anew by NEW-LOOK (owner, 2026-12-24):** Name, Size and Tenant in a card, Reboot and Image in another, Retire apart at the foot, and the image, guest ID and file in closed Details. The dialogs, words, states and refusals below are as they were.

## Context

The owner found the Settings tab's cards too verbose (2026-12-21): "abstract away some of the complexity and make this look and feel like a product and not a process". The mockups redraw the tab. This is presentation only: every refusal, confirmation, plan check, approval and audit entry stays.

## Mockups

- [`settings-tab.html`](../../mockups/console/settings-tab.html): the tab.
- [`settings-tab-rebuild.html`](../../mockups/console/settings-tab-rebuild.html): a dialog open over it.
- [`settings-tab-dialogs.html`](../../mockups/console/settings-tab-dialogs.html): every dialog and its variants.
- [`settings-tab-states.html`](../../mockups/console/settings-tab-states.html): every state.

They replace the Settings cards in `storage.html`, `instance-v2-settings.html` and `instance-move.html`.

## Scope

- **Cards**, in one column: Size (Resize), Image (Rebuild), Tenant (Move), Retire instance (Retire). They replace `_resize`, `_move` and `_retire`.
- **Header:** the instance page's Resize button goes, since the Size card has it (owner, 2026-12-21). Refresh stays.
- **Rebuild:** [#359](https://github.com/hostilecity/op-works/pull/359)'s Rebuild card (`_rebuild.html.erb`) is to follow this design. Whichever merges second brings its card into line; its logic doesn't change.
- **Dialogs** use the existing pattern (`svc-dialog`, the drawer controller, opened by a query parameter), so they work without script. A refused form shows its dialog again with the reason. The Instances row menu and links to `#resize_heading`, `#move_heading`, `#retire_heading` and `#rebuild_heading` open or land on the matching card.

### The Image card's line

| Instance | Line |
|---|---|
| Volumes, no service data on the system disk | Volumes and data are kept. |
| A service's data on the system disk | PostgreSQL's data is not kept. (With volumes: "Volumes are kept. PostgreSQL's data is not.") |
| No volumes and no service data | None |
| PostgreSQL's backup on | Adds "Backed up first." |

"Update available" shows when the family's promoted image isn't the one running, "Up to date" when it is. Rebuild is offered either way.

### What each dialog must say when it applies

- **Resize:** it turns off and on again; past 80% of the host, with Resize anyway; what doesn't fit; a protected instance only grows. The Check button goes: Resize runs the same check before anything opens. Custom's fields show only for Custom.
- **Rebuild:** the image; what is kept, its volumes listed by name ("Volumes: data, logs"); the backup first, and that its failure stops the rebuild; what is replaced (the system disk: packages, system logs, home folders; SSH host keys); that the instance is offline meanwhile, with no duration; data that will be lost, with the name typed; the one-time address change on a first rebuild (`new_mac?`); Skip the backup, which asks for a second factor.
- **Move:** the target and its room; the address change and restart; every access change the card lists today (egress gained by the target's instances, egress lost, neighbours that need a rule, a posture with no web access out, grants that stop covering it); that other changes in both tenants wait; the name typed.
- **Retire:** that it can't be undone; volumes ("Volumes: data, logs") and backups kept; the Cloudflare Tunnel and its hostnames, rules and tenant egress that go with it; a fleet-cmdb host to retire by hand; the name typed.

### States

- **Can't act:** a short reason in place of the button, linking to where it is dealt with. Every refusal of `ResizeRequest`, `RebuildRequest`, `MoveRequest` and `RetireRequest` gets one; the server's checks don't change. A protected instance: "Protected: can't be rebuilt", "Protected: can't be retired".
- **An instance with volumes** shows "Can't move with volumes" in place of Move, linking to its disks (owner, 2026-12-21).
- **Progress:** one line with a link, for all four actions ("Resizing…", "Moving to shop…", "Retiring…"). When a change waits for approval: "Rebuild is ready for your approval", Review. The other cards say "After the rebuild".
- **Failure:** one plain sentence and Retry. It says what state the instance is in: unchanged, off, gone, or rebuilt without its services. Before the apply, Retry opens the dialog again, with the same confirmations; after it, Retry is `rebuild_volumes` or the services Retry. When neither applies, the link is to the change, where Plan again is.

After its button, an action goes where it goes today: to its change's page, or for a rebuild that backs up first, back to this tab.

### As built

- Each refusal is a `Blocked`: the server's words, the card's short reason and where it links. A refused form shows the short one.
- While one action is under way the others say "After the …", but for a reason that will still hold ("Protected: can't be retired").
- A merged retire goes before the instance's other reasons, as main has no file of it any more: "After the retire" while it is under way; once it failed, "Finish the open change first", or "Already being removed" when a plan has seen the file gone, each linked to it. Once it is applied, "Already being removed" has no link: the last retire of that name may be an earlier instance's. So does a change that failed and left the instance off. Only what the tab shows: the server's refusals and their order are the same.
- A system disk's Grow, a volume's change or a services change isn't one of the tab's actions: the cards say "Finish the open change first".
- No tenant with room: "No tenant can take it now", linking to Tenants.
- Retry opens Resize with the size that failed, and Move with its tenant.
- Beyond the mockups, when they apply: Move says that rules for the instance can take up to an hour to follow its new address; Retire lists Cloudflare Access with its hostnames, and says that the console retires its fleet-cmdb host too, or, when it can't know of one, "If db-1 is listed in fleet-cmdb, retire it there".
- "Resize disk" after a failed restore test opens the disk's Grow on Disks.

## Out of scope

Moving an instance with volumes; removing protection; the change and run pages.

## Acceptance criteria

- [ ] The owner has approved the mockups, and the built tab matches them at 1400 and 390 px.
- [ ] No card or dialog says pull request, plan, apply, a file path or an ADR number.
- [ ] Specs cover each state, each conditional line, and that every refusal, typed name and second factor is still enforced.
