# INSTANCE-REBOOT: reboot an instance from its page

Implementation details for the GitHub issue with this key. Requirements: FR-1.2, FR-S.1, FR-S.2, FR-S.4, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21). The inventory is of main at `2f3844a`; paths are under `console/app/` unless they say otherwise.

## What the owner said and agreed to (2026-12-22)

**His words:** "i also need a way to reboot a VM and turn on maintenance mode. Rebooting is straightforward action, but maintenance mode [...]". Maintenance mode is its own issue, INSTANCE-MAINTENANCE.

**Proposed by the coordinator, and he answered "yes":**

- A quick button, not a change through a pull request, and in the audit log.
- A clean guest restart through ESXi, as tenant moves already do.
- Press, confirm, see when it's back.
- Blocked while another change is running on that instance.
- The console's own instance needs extra care, since it would reboot itself.

The mockups and the questions below wait for his answer.

## Mockups

In `docs/mockups/console/`: `instance-reboot.html` (the button), `instance-reboot-dialog.html` (the dialog), `instance-reboot-running.html` (in progress), `instance-reboot-states.html` (every dialog, done, failed, blocked, and Instances).

## Questions for the owner

1. **Can the console's own instance be rebooted from the console?** Suggested: no. It shows "Runs this console: reboot it in ESXi". The reboot would stop the worker doing it and any other run under way, and nothing would be left to say it is back. Rebuild, Restart services and a volume's Grow refuse it for the same reason.
2. **If an instance doesn't answer a clean reboot, should the console offer a forced reset?** Suggested: no, not in this version. The page says it wasn't rebooted, and a reset stays in ESXi. A reset is like pulling the plug: data not yet written can be lost.
3. **Does Reboot ask for an authenticator code?** Suggested: yes, under the 8-hour rule he chose in [CODE-DIALOG](code-dialog.md), so at most once in a working session. No approval step, and not on the list that always needs a new code.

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

1. **Checks again** what the button checked, then reads the power state and the tools live. Off, or tools not running: it stops, with nothing asked.
2. **Looks for a running backup** over SSH, as `ansible/backup_now.yml` does, since the instance's own timer starts backups the console doesn't know of. One running: it stops. If SSH doesn't answer, it goes on: that may be why he is rebooting.
3. **Asks for the restart** and notes the time.
4. **Waits until it is back**, up to 10 minutes.
5. **Starts a services check** (`Runs.check_services!`), a run of its own, when it has services. The Services signal shows the result. A failed check never turns the reboot into a failed one.

### What "back" means

Both of these:

- the guest tools run;
- SSH answers, and the server's uptime (`/proc/uptime`) is less than the time since the restart was asked. This proves that it restarted, without comparing clocks or catching the moment the tools stop.

Without Instance access, back means that the tools were seen to stop and then run again. The services check isn't part of "back".

"Away for 48 seconds" is from the last answer before to the first one after, so it is right to within one look (5 seconds).

### What blocks it

In the button's place, checked again by the server when the form is posted and by the worker before it asks.

| When | Words |
|---|---|
| A change of it is being applied (resize, rebuild, move, retire, rename, a volume, its services), or a run that writes on it is queued or running (`service_install`, `services_restart`, `runner_restart`, `volumes`, `postgres_maintenance`, `postgres_upgrade`) | Reboot after the resize (linked) |
| `backup_now`, `restore` or `restore_test` is running, or its rebuild's backup holds it (`RebuildRequest.hold_refusal`) | Reboot after the backup (linked) |
| It is off or suspended, as last read | Powered off: can't reboot |
| It runs the console | Runs this console: reboot it in ESXi (question 1) |
| Not created yet, or already being removed | As the Settings cards |
| vSphere isn't set up | Set up vSphere first |

- **A change waiting for approval doesn't block it:** nothing is running.
- **A read or a check** (`service_check`, `size_check`, the five-minute reads) doesn't block it either. The reboot waits its turn on the `ansible:<instance>` key, and the page says so.
- **Guest tools missing** isn't known until the worker looks, so it is a failure ("web-1 was not rebooted: its VMware Tools isn't running"), not a blocked button.
- **A protected instance** can be rebooted.

### And the other way round

While a reboot is queued or running:

- Resize, Rebuild, Move and Retire say "After the reboot". An apply of a change on this instance parks (`Runs::Parked`) until the reboot ends.
- Back up now is refused.
- Ansible runs wait on the shared key.

Both sides check under one advisory lock per instance, so neither can start between the other's check and its start.

### When it fails

| What happened | The page says | Button |
|---|---|---|
| Refused before asking: tools, power, a backup, vSphere | Was not rebooted, and why | Retry |
| Asked, and after 10 minutes its uptime shows no restart | Is still running; it may yet restart | Retry |
| It went down and isn't back in 10 minutes | Isn't back after 10 minutes; look in ESXi | Check again |
| The worker stopped, or vSphere stopped answering, after asking | Can't tell whether it's back | Check again |

Check again runs steps 4 and 5 only. It never restarts anything, so it is safe to press. The request is recorded before it is sent, so an interrupted run is never shown as "was not rebooted".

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

- Reboot is in the header, on every tab, beside Refresh. The Instances row menu gets it too, opening the same dialog.
- One status line under the header, shared with INSTANCE-MAINTENANCE (`instance-actions.css`). "Back" stays for 10 minutes; a failure stays until the next reboot or Check again.
- No duration is promised.
- One instance at a time: no reboot of several from Instances.

## Text the build changes

Proposed, not approved, and not changed in the mockup pull request.

**ADR 0001, a new exception.** "It never [...] changes vSphere, Cloudflare or DNS except by applying a merged commit" gets:

> **Exception: rebooting an instance (INSTANCE-REBOOT).** On an operator's request the worker asks one instance's guest to restart, through vSphere's `RebootGuest`, with no commit and no approval. It changes no configuration: git, Terraform's state and the instance's settings are the same before and after. It covers this one call: no power off, power on or reset.

**ADR 0003, one job type:**

> `reboot` (tenant, instance, look_only): opens the vSphere credential, and Instance access when set up. Asks the guest to restart and waits until it is back. Never for the console's own instance.

**`docs/requirements.md`, a new FR-2.5 Reboot:**

> An operator can reboot an instance from its page: a clean restart of its guest, confirmed in a dialog, with a second factor (FR-S.2), no pull request and no approval. It is refused while a change or a backup runs on it, and for the console's own instance. The page shows when it is back. (Owner, 2026-12-22)

FR-S.2's list of what waits for an approval doesn't change. CODE-DIALOG's table gains the purpose `reboot_instance`, on the 8 hours.

## Hand test, before the build is merged

On a throwaway instance: a clean reboot, timed; one with `open-vm-tools` stopped; one with a unit that is slow to stop. Each time, what `RebootGuest` answers, and when the tools and SSH come back.

## Risks

- **`RebootGuest` confirms nothing.** That is why "back" is read from the server's uptime.
- **A container without a restart policy stays down.** PostgreSQL's has one (`unless-stopped`); an app's is its own. The services check covers only services the console installs.
- **A job or backup that starts between the check and the restart is cut off.** The window is seconds.

## Out of scope

Power off, power on, forced reset (question 2), scheduled reboots, rebooting several at once, maintenance mode.

## Acceptance criteria

- [ ] The owner has approved the mockups and answered the questions; the built screens match at 1400 and 390 px.
- [ ] A reboot is reported as back only when the server's uptime shows that it restarted.
- [ ] Specs cover every row of "What blocks it", both directions, and the race between a reboot and an apply.
- [ ] A failure says what is true, and Check again restarts nothing.
- [ ] The audit log has who asked and how it ended. ADR 0001, ADR 0003 and the requirements say what is above.
