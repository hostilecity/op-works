# CHANGE-STEPS: a change's runs as one live list of steps

Implementation details for the GitHub issue with this key. Requirements: FR-S.1, FR-S.6. After [CHANGE-PAGE](change-page.md), whose owner decisions and rules apply. The screens follow the [Screen principles](../../mockups/README.md) (owner, 2026-12-21). Mockups: `change-running.html`, `change-done.html`, `change-failed.html`, `change-move.html`.

## What to build

- **Record steps.** Only a move records its steps today (`move_step`); every other kind has log lines alone. The worker records each step it already takes: change, run, name, state, start, end, and the first and last log line. A resumed or repeated change adds a new attempt; the page shows the latest, and earlier ones stay in Technical details.
- **Recording never changes the work.** A failure to record is logged and swallowed. No job gains, loses or reorders anything.
  The jobs tell `Runs::StepRecorder` what they are about to do; it writes `change_steps` in a savepoint of its own and raises nothing. Every example of the job specs runs with each record call failing. A row holds fixed names and notes, a tenant's key (`subject`, where each tenant has a step of its own) and log line numbers, never text.
- **View log** shows that step's lines in place, the newest 2,000 as today, with the count of earlier ones. It isn't announced to screen readers; a step's change of state is.
- **Runs that follow an apply belong to the change.** Some name it already (`service_install`, `fleet_retire`, `pull_close`, `abandon`). `volumes`, `services_restart`, `tenant_assign` and `tenant_unassign` don't, so the change that started one records it. When one was already on its way, the change records that one only if it was still queued, or started after this apply finished: one running before that may have read main without the change. Otherwise no run is recorded, with a note that another was going, and the page offers Try again. A rebuild's volumes run must be its own: only that one trusts the new instance's key and installs its services.
- **Done** shows only once those follow-ups have finished too (owner, 2026-12-21), on the page only. `state` still becomes `applied` when it does today, so holds, retries and later changes behave the same.
- **Not steps:** closing the pull request, the refresh after an apply and the services check after an install. They're housekeeping, listed in Technical details. A closing that fails still shows in the bell, or on the change, as it does today.
- **Changes from before this ships** show their runs in Technical details and no steps.

## Reading what was recorded

`ChangeSteps` reads each step with its run, so nothing depends on a worker saying that it stopped:

- A step left running by a run that ended is failed, or done when that run succeeded or the change was applied. One whose change was rejected while it waited is stopped.
- A step that is a run of its own has that run's state. If it failed or couldn't start, a later run of the same work for the same target counts, wherever it was started: one that succeeded, else the latest. For services, so does a services change applied since. Until the run that starts it has ended, one with no run yet waits.
- The instance is followed to the tenant a later move took it to, for that lookup and for Try again. Once it's gone, the page says so and asks for nothing: "Not finished" instead of "Needs attention" (chosen while building, 2026-12-22; the owner was told). A later request for the name ends the old instance too. A Grow whose instance was off and is gone since reads the same.
- A later applied rebuild takes the place of an earlier one's volumes and services, of a request's services and of a move's restart of its containers: nothing is asked for.
- A rebuild's Try again shows only while the console would accept it (`RebuildRequest.retry_change`). While another rebuild was started since, the page leads to Settings. After a move it can't be tried again: the page says to forget the old SSH key, and leads to the Services tab until its services are applied there.
- A restart vSphere refused reads "Restart it yourself now, if you haven't already" until the move sees the instance's new address.
- "Couldn't start db-1" is said only while the change's power record says it may be off.
- A resumed move also lists what its earlier attempts did.
- Steps to come are worked out from the change's kind, and go once it's applied, except a filesystem that waits for its instance and a rebuild's services that wait for its volumes.
- fleet-cmdb's step is what the change says of its host (`fleet_state`), with its card as today. One still "retiring" when its run has ended needs attention, with Try again.
- An open log stays the same box when its step ends, so the reader's place and focus stay. Auto-scroll is only on a log that still grows. Lines written after the last step are counted under it, with a link to the run's full log.

**Approve, Try again, Resume, Undo the move and Tidy up** land on the change's page. A follow-up's retry lands where it does today.

## Final checks

The first step of every kind, from the approval to the first thing touched:

1. wait for an earlier apply on the same root or instance, then for CI;
2. check the holds, and whatever that kind checks again;
3. merge;
4. plan main and compare it with what was approved; for a Grow, also check that the new size is more than vSphere has.

For a kind with nothing to merge it's 1 and 4. For a delete of an attached volume, the unmount comes between 2 and 3, so Final checks is followed by Unmount and the compare is part of Delete the disk.

## Steps of each kind

"→" starts a run of its own.

| Kind | After Final checks |
|---|---|
| `request` | Create web-1 (its address and volumes in the same apply) → Install its services → Check its volumes |
| `resize` | Resize web-1, or Grow the system disk, then Grow the filesystem (a run of its own, SYSTEM-DISK-GROW). Terraform restarts it inside this step, so there is no separate one |
| `retire` | Delete old-1 (its address, tunnel and Cloudflare Access in the same apply; volumes detached and kept) → Retire its host in fleet-cmdb |
| `volume_add`, `volume_attach` | Attach volume data → Set it up (formats only a blank disk, then mounts it) |
| `volume_grow`, attached and running | Shut down db-1; Grow the disk; Start db-1 (waits for it to boot; if the size vSphere then has isn't the new one, Grow the disk is what failed) → Grow the filesystem |
| `volume_grow`, attached and off | Grow the disk; "Grow the filesystem" waits until db-1 runs |
| `volume_grow`, unattached | Grow the disk |
| `volume_delete`, attached (only one merged before it was refused, below) | Unmount volume logs; Delete the disk |
| `volume_delete`, unattached | Delete the disk |
| `services` | Update db-1's services |
| `services`, installing a tunnel or changing its routes | Update the tunnel in Cloudflare; Update db-1's services |
| `services`, removing the agent | Uninstall the agent → Retire its host in fleet-cmdb; Update db-1's services, at the same time |
| `services`, removing a tunnel | Stop the tunnel; Delete it in Cloudflare; Update db-1's services |
| `services`, removing the runner | Remove the runner (after its job); Update db-1's services |
| `access`, `access_migrate` | Update the firewall |
| `access_control` | Update Cloudflare Access, one step per tenant |
| `access_list` | Update Cloudflare Access, one step per tenant; Save the list |
| `tenant`, create | Prepare shop; Create its network on the host; Create it on the firewall → Assign its interface. Then Finish setting up shop needs its own approval, as today |
| `tenant`, assign | Set up its addresses and rules |
| `tenant`, root | Prepare shop |
| `tenant`, drop | Remove its rules and addresses → Unassign its interface |
| `tenant`, remove | Delete its network on the firewall; Delete it on the host |
| `tenant_root` | Delete the tenant. Its rechecks and the merge are Final checks, under the root's lock |
| `rename` | Change its name and DNS name; Update access rules (when a rule names it); Point its hostnames at its new name (when a tunnel routes to it and the DNS name changes); Change its hostname (when the name changes) |
| `move` | Connect app-1 to shop's network; Release it from lab; Move its outbound rules; Restart app-1; Get its new address; Update its DNS name; Move its services, backups and history → Restart its containers (with Docker) |
| `volume_detach` | Unmount logs (and the merge); Detach logs. An instance that is off by then has nothing to unmount: "db-1 was off already" |
| `tidy` | Finish tidying up |
| `revert` | Put its files back; Release the hold |
| `rebuild` | Shut down db-1; Replace db-1 (its volumes detached and attached again, its address updated in the same apply) → Check its volumes → Install its services |

Deleting an attached volume is refused everywhere since [VOLUME-DELETE-ATTACHED](volume-delete-attached.md) (#373). Its two steps are only for a Delete merged before that, whose plan shows the volume on no instance.

A move without outbound rules still runs that step: it reads "No outbound rules to move". A step skipped because it was done already ("db-1 was off already", "already on shop's network") says so and counts as done. When vSphere won't restart app-1, that step carries a note that it's to be restarted by hand, and the worker waits for its new address all the same.

Before approval, Checking is one run (`propose` or `service_propose`) and shows as a status, not a list.

## Failure

A step that fails is red, and later steps stay "not started". The page's headline is that step's failure ("Couldn't start db-1"). Its card and its one action come from CHANGE-PAGE's table.

| Follow-up that failed | Try again is today's |
|---|---|
| `volumes` | Retry on its run |
| `service_install` | Retry on the Services tab; Check and approve when main's files changed since |
| `services_restart` | Retry on its run; the move stays done |
| `fleet_retire` | Retire in fleet-cmdb again |
| `tenant_assign`, `tenant_unassign` | The tenant page's own step, linked |

## Answered

- **(owner, 2026-12-21)** Done waits for the runs that follow an apply, as above.
- Proposed by the design, approved with the mockups (2026-12-21): **Final checks is a step.** The owner's sketch began at "Shut down db-1", but it can take minutes, and it's the last point where Reject works.
