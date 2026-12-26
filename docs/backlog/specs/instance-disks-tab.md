# INSTANCE-DISKS-TAB: a Disks tab on an instance's page

Implementation details for the GitHub issue with this key. Requirements: FR-7.1, FR-2.3, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

**Built,** Detach included ([VOLUME-DELETE-ATTACHED](volume-delete-attached.md)). The owner approved the mockups on 2026-12-23: see [Approved](#approved).

## What the owner said (2026-12-23)

> in general i think we should add a disk tab to the instance itself so i can detach and grow (and other operations?) from the instance itself. thoughts?

The coordinator suggested what goes on it, and he answered "draw disk tab". The tab, with Detach and Grow, was his idea. The rest was a suggestion until he approved it.

## Approved

The owner was asked "Do you approve the Disks tab, including the change to the main Disks page?" and answered "looks good!" (2026-12-23). The change to the main page, as it was put to him: attached disks lose their buttons there and open the tab; Add volume moves to the tab; unattached volumes keep Attach, Grow and Delete.

**Detach isn't covered by that.** He approved its design on its own the same day, and its hand test passed.

## Mockups

In `docs/mockups/console/`: `instance-disks.html` (the tab), `instance-disks-dialog.html` (Add volume, open), `instance-disks-dialogs.html` (every dialog), `instance-disks-states.html` (every state) and `instance-disks-overview.html` (the main Disks page). A yellow dashed outline marks what comes with #413.

**What they replace in #413,** once both are approved:

| #413's drawing | Then |
|---|---|
| `disks-detach.html` | `instance-disks.html` for attached volumes, `instance-disks-overview.html` for the page |
| `disks-detach-dialog.html` | The same dialog, over the tab |
| `disks-detach-states.html`: attached, in use, off, the console's own, detaching, the permission | `instance-disks-states.html` and `instance-disks-dialogs.html` |
| `disks-detach-states.html`: unattached | Stays, on the main page |
| The four `change-detach-*.html` | Stay |

One difference: #413 draws Grow on a volume of the console's own instance. `VolumeChangeRequest` refuses that today, so here "Runs the console" takes the place of both buttons.

## The tab

`?tab=disks`, after the service tabs and before Settings (`InstancesHelper::INSTANCE_TABS`). On a phone the tab bar scrolls sideways and starts at the left, so Disks can be out of sight: the chosen tab is scrolled into view when the page opens.

- **A card per disk,** the system disk first, then volumes by name: name, size, where it is mounted, the services with data on it (`service_data`), its use, its buttons. On a phone, or wherever the card is narrow, these stack, with the buttons last.
- **Use** is `disk_use`'s words: "46% · 18 of 40 GB", or "71% · Fills by 10 Feb 2027" in red when it fills within the alert's time. New: amber from 80%, as the Disk signal has it.
- **On top:** when the disks were measured, Attach volume and Add volume.

Not here: Delete (detach first, then delete on Disks), shrinking, and backups of volumes (#367).

## Same requests, other place

`ResizeRequest` with `disk_only`, `VolumeRequest` and `VolumeChangeRequest` stay as they are, with their checks, locks and approvals. The dialogs move to the tab, opened by a query parameter as Settings' are, so they work without script. A refused form comes back to the tab with its dialog open.

What the dialogs change:

- **No Instance field.** It comes from the page's address, never from the form.
- **Attach asks for the volume:** the tenant's unattached ones, each with its size and where it is from. On the main page it still asks for the instance.
- **Plain words,** which are PLAIN-SCREENS' row 13: Grow, Add volume and Attach on the buttons, "Needs approval" beside them, "db-1 turns off and on again".
- **That line shows only when it is true:** growing an attached volume of a running instance, or the first volume of a running one.
- **An instance that is off** (corrected while building, 2026-12-23): growing a volume leaves it off (`Runs::VolumeSequence`), and the dialog says the new space is there once it is on. **Growing its system disk, or adding or attaching a volume, turns it on,** and the dialog says "web-1 is off. This turns it on, then off again." (the owner's rule of 2026-12-26, [INSTANCE-POWER](instance-power.md)) By the vSphere provider's source, every update of a VM ends with powering it on, whatever it was before (`resource_vsphere_virtual_machine.go`, `resourceVSphereVirtualMachineUpdate`). That hasn't been seen in a real apply. The mockups were drawn before this was found.

As today and not drawn: Grow anyway, past 80% of the host.

## When something can't be done

**A reason for the whole instance is said once,** in place of Add volume and Attach volume. No disk then has a button. Its words are `ResizeRequest#blocked`'s short ones, as on Settings: "Finish the open change first", "Refresh first: its size isn't known yet", "Not created yet", "Managed by hand: can't be changed here". The last says "changed" where Resize says "resized".

**A reason for one disk or button takes that button's place:**

| Button | Reason | When |
|---|---|---|
| Grow, of a volume | Runs the console | The console's own instance. Its system disk can grow |
| Detach (#413) | In use: can't detach | A service has data there. The card names it |
| Detach (#413) | Start web-1 first | The instance is off |
| Detach (#413) | Runs the console | The console's own instance |
| Add volume | Runs the console | The console's own instance has no volume yet: its first would turn it off |

The server checks everything again when a form is sent.

## Progress and failure

One status line on the disk's card, as on Settings (`_setting_status`): "Growing to 200 GB…", "Grow to 200 GB is ready for your approval", "Adding…", "Attaching…", "Detaching…", with Details or Review. A volume being added or attached has a card already. The page reloads as its runs go on.

A failure is one sentence. Retry opens the dialog again when nothing was changed. After that, Details leads to the change's page, where it goes on. How long a failure stays follows Settings' rule (`InstanceSettings`). An Add that failed has no volume to show, so its line stands on top: "Adding uploads failed. Nothing was added."

**Grown while the instance was off:** "More space to use once web-1 is on", then Grow filesystem once it is on. No size is given, as the mockups have it: what was there before isn't recorded. It is today's button (`mount_volumes`). It is hidden only while the volumes step would be refused: a volume's change or a rebuild is open.

**A system disk's filesystem** is grown by the console after its Grow ([SYSTEM-DISK-GROW](system-disk-grow.md)). The dialog's line about growing it by hand, which the mockup still has, is gone.

**When vSphere and Terraform disagree on a volume's size,** the card keeps today's note under its size. It isn't drawn.

## The main Disks page

It stays the overview of every disk, with its search, filters, states and CSV. Attached rows lose their buttons, and "Can't delete yet: attached to db-1" goes with them. The disk's name links to the tab. A change that is open shows its state in the row, and the tab has its link. On a phone, "None" and "—" are left out.

These then open the tab: the Disk signal, the Instances table's disk chip, the disk-fill alert, "Grow it on Disks" in Resize, PostgreSQL's "Resize disk", and "Can't move with volumes" in Settings. Old addresses that open a dialog for an attached disk (`?grow=`, `?grow_volume=`, `?add=1` with an instance) redirect to it. **A form from a page opened before the tab** still posts to its old address, which takes it. One that is refused goes on at the tab, with what was typed and why.

## In the new look

Since [NEW-LOOK](new-look.md) the tab is one list instead of a card per disk, with a tile and the main page's bar. Its texts, buttons, reasons, status lines and dialogs are as above. A bar is red when the disk is nearly full, by the bell's rule. Its size, mount and what it holds are under its name.

## Without Detach

Everything but Detach can be built first: the tab, Grow, Add volume, Attach volume and the main page. A volume then has only Grow, and no line about Delete. To delete an attached volume stays as today: retire its instance first. #413's build adds the button, its reasons and its dialog to the tab: one more `DiskAction` (`InstanceDisksHelper#disk_actions`), a dialog and an action of `InstanceDisksController`.

## Docs the build changes

FR-7.1 and FR-2.3 in [requirements.md](../../requirements.md) (where disks are changed), [volume-disks.md](volume-disks.md), and PLAIN-SCREENS' row 13.

## Acceptance criteria

- The built screens match the approved mockups at 1400 and 390 px, with JavaScript or without.
- Each action opens the same change as before, with the same refusals and approval. The instance can't be changed by the form, and a volume of another instance or tenant is refused.
- Every reason above shows in its button's place, and a reason for the whole instance only once.
- The line about turning off shows exactly when the instance will turn off.
- Every link to an instance's disks opens its tab. The main page has buttons only for unattached volumes.
