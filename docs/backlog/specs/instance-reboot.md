# INSTANCE-REBOOT: reboot an instance from its page

Implementation details for the GitHub issue with this key. Requirements: FR-1.2, FR-2.5, FR-S.1, FR-S.2, FR-S.4, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21). The inventory is of main at `2f3844a`; paths are under `console/app/` unless they say otherwise.

## What the owner said and agreed to (2026-12-22)

**His words:** "i also need a way to reboot a VM and turn on maintenance mode. Rebooting is straightforward action, but maintenance mode [...]". Maintenance mode is its own issue, INSTANCE-MAINTENANCE.

**Proposed by the coordinator, and he answered "yes":**

- A quick button, not a change through a pull request, and in the audit log.
- A clean guest restart through ESXi, as tenant moves already do.
- Press, confirm, see when it's back.
- Blocked while another change is running on that instance.
- The console's own instance needs extra care, since it would reboot itself.

He approved the mockups the same day ("reboot lgtm"), with the suggested answer to each question: see [Answered](#answered). The rest of this spec, the ADR text included, is how the build does it, and isn't his wording.

## Mockups

In `docs/mockups/console/`: `instance-reboot.html` (the button), `instance-reboot-dialog.html` (the dialog), `instance-reboot-running.html` (in progress), `instance-reboot-states.html` (every dialog, done, failed, blocked, and Instances).

## Answered

The owner was asked "Do you approve the Reboot screens, with my suggestions for all three?" and answered "reboot lgtm" (2026-12-22).

1. **The console's own instance can't be rebooted from the console.** It shows "Runs this console: reboot it in ESXi". The reboot would stop the worker doing it and any other run under way, and nothing would be left to say it is back.
2. **No forced reset.** If an instance doesn't answer a clean reboot, the page says it wasn't rebooted, and a reset stays in ESXi. A reset can lose data not yet written.
3. **Reboot asks for a code under the 8-hour rule** of [CODE-DIALOG](code-dialog.md). No approval step, and it isn't on the list that always needs a new code.

## How it works today

- **The restart exists.** `VsphereGuestinfo#reboot` (`services/vsphere_guestinfo.rb:64`) calls `RebootGuest`. Only a move uses it (`jobs/runs/move_work.rb:234`), then waits up to 15 minutes for an address. It returns as soon as the guest is asked: success doesn't mean the guest restarted.
- **The rest of what is needed exists too:** `power_state` (`:75`) and `tools_running?` (`:86`). `VolumeSequence` waits up to 10 minutes for the tools after a power-on (`jobs/runs/volume_sequence.rb:32`, `#booted`), but reports slow tools as a log line, not a failure.
- **The permission exists.** `VirtualMachine.Interact.Reset` is in `NEEDED` in `services/integrations/checks/vsphere.rb:14`, so the vSphere test already fails without it. No new permission.
- **Concurrency.** Ansible runs on an instance share the key `ansible:<instance>`. Three things don't: applies (`apply:<root>`), Back up now (`backup_now:<instance>`) and vSphere work inside an apply (a Grow's or a rebuild's shutdown, a move's restart). The key alone therefore doesn't keep a reboot apart from them.
- **`RootHold`** (`models/root_hold.rb`) covers a whole tenant root during a move, not one instance.
- **The console's own instance** is `MoveRequest.console_vm?` (`models/move_request.rb:48`). `restart_services` refuses it (`controllers/instances_controller.rb:199`).
- **A protected instance** is one that is never destroyed or shrunk (`models/instance.rb:48`). A reboot does neither.

## The build

### One new job type, `reboot`

Parameters: `tenant`, `instance`, and `look_only` (true for Check again). Nothing else comes from the browser. It needs vSphere; it uses Instance access when that is set up. Started with `Runs.start_once!`, so a second press starts nothing. None of ADR 0003's job types fits: `services_restart` restarts Docker over SSH, and the rest restart an instance only inside an approved change.

1. **Checks again** what the button checked ([below](#who-goes-first)), then reads the power state and the tools live. Off, or tools not running: it stops, with nothing asked.
2. **Looks over SSH** for a running backup, as `ansible/backup_now.yml` does, since the instance's own timer starts backups the console doesn't know of. One running: it stops. The same look reads the boot id (`/proc/sys/kernel/random/boot_id`), which is new at every boot. If SSH doesn't answer, it goes on without either: that may be why he is rebooting.
3. **Saves `asked_at` and the boot id on the run, then asks** for the restart. Saved first, so a run cut off at any point is never taken for one that asked nothing.
4. **Waits until it is back**, up to 10 minutes.
5. **Starts a services check** (`Runs.check_services!`), a run of its own, when it has services. The Services signal shows the result. A failed check never turns the reboot into a failed one.

**Check again** (`look_only`) runs steps 4 and 5 only. It reads `asked_at` and the boot id from the instance's latest reboot run that has an `asked_at`. With none, nothing was ever asked: the page says "was not rebooted", with Retry.

### What "back" means

The guest tools run, SSH answers, and the server's boot id isn't the one saved. When no boot id was saved, its uptime (`/proc/uptime`) must be less than the time since `asked_at`.

Without SSH, because Instance access isn't set up or sign-in fails, "back" is never said, only what was seen:

- **The tools run:** it is running, and whether it restarted isn't known, even when they were seen to stop. The tools can be restarted alone.
- **SSH showed the new boot and then stopped answering:** it restarted, but the console can't sign in to it.

(Corrected while building: tools that stopped and ran again were taken for a restart.)

"Away for 48 seconds" is from the last answer before to the first one after, so it is right to within one look (5 seconds).

### What blocks it

In the button's place, checked again by the server when the form is posted and by the worker before it asks.

| When | Words |
|---|---|
| A run that writes on it is queued or running (`service_apply`, `service_install`, `services_restart`, `runner_restart`, `volumes`, `postgres_maintenance`, `postgres_upgrade`) | Reboot after the services change (linked) |
| An apply on its tenant's root is past its wait for CI, for this instance or another one | Reboot after the resize, or after db-1's resize (linked) |
| A move holds its tenant's root (`RootHold`) | Reboot after the move (linked) |
| `backup_now`, `restore` or `restore_test` is running, or its rebuild's backup holds it (`RebuildRequest.hold_refusal`) | Reboot after the backup (linked) |
| It is off or suspended, as last read | Powered off: can't reboot |
| It runs the console | Runs this console: reboot it in ESXi |
| Not created yet, or already being removed | As the Settings cards |
| vSphere isn't set up | Set up vSphere first |

- **A change waiting for approval doesn't block it:** nothing is running.
- **A read or a check** (`service_check`, `size_check`, the five-minute reads) doesn't block it either. The reboot waits its turn on the `ansible:<instance>` key, and the page says so.
- **Guest tools missing** isn't known until the worker looks, so it ends the run ("web-1 was not rebooted: its VMware Tools isn't running"), not a blocked button.
- **A protected instance** can be rebooted.

### Who goes first

**The earlier one wins.** An apply plans its tenant's whole root, reading every instance in it, so an instance that is booting can fail another one's apply or show as drift. Reboots and applies therefore keep apart per root, not per instance.

- **One advisory lock per tenant root.** A reboot takes its place under it when it is pressed: its run is created there, after the checks above. An apply takes the same lock when its wait for CI ends, before its merge. A move takes its roots' locks in its usual order.
- **A reboot is queued or running on an instance of the root:** the apply parks (`Runs::Parked`) before its merge, or before its first plan when it is merged already, and goes on once the reboot ends.
- **An apply is past that point:** a reboot of any instance in the root is refused.
- **The worker's second check** counts only what had started before this reboot took its place. An apply parked for it, a change approved since, and an Ansible run queued behind it don't count, so a reboot never refuses itself.
- **Ansible runs** on the instance share its `ansible:<instance>` key: those before the reboot finish first, those after it wait.
- **Back up now** has its own key, so it is refused while a reboot is queued or running, under the same lock.
- **On the Settings tab,** Resize, Rebuild, Move and Retire say "After the reboot". A change that waits for approval can still be approved: its apply parks.

### When it doesn't end with "back"

| What happened | The page says | Button |
|---|---|---|
| Refused before asking: tools, power, a backup, vSphere | Was not rebooted, and why | Retry |
| Asked, and after 10 minutes SSH shows the same boot | Is still running; it may yet restart | Retry |
| SSH showed the new boot, then stopped answering | Restarted, but the console can't sign in to it | Check again |
| Tools run, whether or not they were seen to stop, no new boot seen over SSH | Is running; the console can't tell whether it restarted | None. It ends there |
| It went down and isn't back in 10 minutes | Isn't back after 10 minutes; look in ESXi | Check again |
| vSphere stopped answering after asking | Can't tell whether it's back | Check again |

**If the worker is stopped,** the run ends as interrupted (`Runs.recover_interrupted!`), and what it saved decides:

| Stopped during | Saved | The page says |
|---|---|---|
| 1 or 2 | No `asked_at` | Was not rebooted. Retry |
| 3, after saving and before asking | `asked_at` | Can't tell whether it's back. Check again then finds the same boot: still running |
| 3, after asking, or 4 | `asked_at` | Can't tell whether it's back. Check again |
| 5 | `asked_at` and that it is back | Is back. Its services check may not have started: Check now, on the Services tab |

**Retry** opens the same dialog. When an earlier request was sent and never seen to act, the dialog adds "The first request may still restart it too."

**Check again** never restarts anything, so it is safe to press.

### The dialog

It says what goes down, only when it applies:

- hostnames routed to it by any instance's tunnel, in any tenant (`vm` in each `InstanceService`'s routes);
- when it runs a tunnel, every hostname on that tunnel, other instances' too;
- a GitHub job that was running when the runner was last read (`RunnerRead`), which is cut off.

A tunnel that wasn't installed through the console can't be seen, so its hostnames aren't listed. On main no instance has a console tunnel yet, so today no hostname would show.

No name is typed: nothing is destroyed.

### Audit log and Activity

`instance.reboot_requested` ("Reboot requested") with who asked, beside the existing `run.started` and `run.finished`. The code it relied on is recorded as CODE-DIALOG says. The run belongs to no change, so it is under Other activity.

## Chosen while designing

- Reboot is in the header, on every tab, beside Refresh. The Instances row menu has it too, first in the list, opening the same dialog. When it is blocked, the menu leaves it out.
- One status line under the header, shared with INSTANCE-MAINTENANCE (`instance-actions.css`). "Back" stays for 10 minutes; a failure stays until the next reboot or Check again.
- No duration is promised.
- One instance at a time: no reboot of several from Instances.

## Chosen while building

- **A press stands for 15 minutes.** A reboot still waiting then (the worker was down, or a long check ran before it) ends with "was not rebooted: it waited too long" and Retry, by the worker before it asks or by the every-minute recovery. It never restarts an instance hours later, and the applies behind it go on.
- **An apply's turn** is recorded on its run (`runs.turn_roots`), under the root's lock. A services change that writes a tunnel applies the root's Terraform too, so it takes a turn; other services changes don't.
- **A move takes its roots' locks sorted**, not in its Terraform locks' order (target, source, network): two moves between the same tenants in opposite directions could otherwise wait for each other.
- **A look over SSH is one fixed `ssh` command,** not a play, as a play every 5 seconds is too slow. Same user, key and pinned host keys. It connects to the instance's DNS name, as the inventory does, so no clone is needed. `ssh` joins the tools the worker may run.
- **Which refusal of `RebootGuest` counts:** a fault from the host asked for nothing, so it is "was not rebooted: vSphere refused it". No answer, or an error that isn't a fault, may have come after the guest was asked, so the worker waits all the same.
- **Without Instance access** the wait ends as soon as the tools have stopped and run again: nothing more could be learned. It ends with "can't tell whether it restarted". The log says when Instance access isn't set up or its key can't be opened, and that a running backup wasn't looked for.
- **When SSH shows the new boot but the tools aren't running** after 10 minutes, it isn't back. If vSphere isn't answering then, it can't tell.
- **Check again doesn't hold the root:** an apply doesn't wait for it, and it isn't refused. While it looks, the line says "Checking whether web-1 is back…". It says how long the instance was away only if it saw both ends.
- **Each run that blocks is named for what it is:** the services change, services restart, runner restart, volume setup, PostgreSQL maintenance or update, backup, restore, restore test. Suspended says "Suspended: can't reboot".
- **On the Settings tab** a card's own reason stays during a reboot, as in the mockup.
- **How it ended is the run's failure reason** (`not_rebooted`, `still_running`, `no_sign_in`, `not_known`, `not_back`, `lost`), so the audit log's `run.finished` says it.
- **A queued reboot whose job the queue lost** (the worker killed as it took it) is ended by the every-minute recovery, so no apply waits for it for good.
- **What stops a reboot is said before a code is asked for,** so none is spent on it, and checked again under the root's lock.

## Text the build changes

Proposed, not approved, and not changed in the mockup pull request. Changed in the build's, for the owner's approval there.

**ADR 0001, a new exception.** "It never [...] changes vSphere, Cloudflare or DNS except by applying a merged commit" gets:

> **Exception: rebooting an instance (INSTANCE-REBOOT).** On an operator's request the worker asks one instance's guest to restart, through vSphere's `RebootGuest`, with no commit and no approval. It changes no configuration: git, Terraform's state and the instance's settings are the same before and after. It covers this one call: no power off, power on or reset.

**ADR 0003, one job type:**

> `reboot` (tenant, instance, look_only): opens the vSphere credential, and Instance access when set up. Asks the guest to restart and waits until it is back. Never for the console's own instance.

**`docs/requirements.md`, a new FR-2.5 Reboot:**

> An operator can reboot an instance from its page: a clean restart of its guest, confirmed in a dialog, with a second factor (FR-S.2), no pull request and no approval. It is refused while a change or a backup runs on it, and for the console's own instance. The page shows when it is back. (Owner, 2026-12-22)
> A reboot and an apply on the same tenant's root never overlap: the earlier one goes first.

FR-S.2's list of what waits for an approval doesn't change. CODE-DIALOG's table gains the purpose `reboot_instance`, on the 8 hours.

## Hand test, before the build is merged

On a throwaway instance: a clean reboot, timed; one with `open-vm-tools` stopped; one with a unit that is slow to stop. Each time, what `RebootGuest` answers, and when the tools and SSH come back.

## Risks

- **`RebootGuest` confirms nothing.** That is why "back" is read from the server itself.
- **A container without a restart policy stays down.** PostgreSQL's has one (`unless-stopped`); an app's is its own. The services check covers only services the console installs.
- **A job or backup that starts between the check and the restart is cut off.** The window is seconds.

## Out of scope

Power off and power on (built since by [INSTANCE-POWER](instance-power.md)), forced reset, scheduled reboots, rebooting several at once, maintenance mode.

## Acceptance criteria

- [x] The owner has approved the mockups and answered the questions (2026-12-22).
- [x] The built screens match at 1400 and 390 px.
- [x] A reboot is reported as back only when the server's boot id changed or, with none saved, its uptime shows that it restarted.
- [x] Specs cover every row of "What blocks it"; a change approved, and an Ansible run queued, while a reboot waits, which then goes ahead; an apply of another instance in the root, in both orders; and the race for the lock.
- [x] Specs cover every row of both tables of endings, with the worker killed at each step. Check again restarts nothing.
- [x] A spec checks that `console_vm` in `config/console.yml` names an instance that exists in the repository, so the refusal can't quietly stop matching.
- [x] The audit log has who asked and how it ended. ADR 0001, ADR 0003 and the requirements say what is above.
