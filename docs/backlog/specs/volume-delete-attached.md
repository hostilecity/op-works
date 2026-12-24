# VOLUME-DELETE-ATTACHED: detach a volume, then delete it

Implementation details for the GitHub issue with this key. Requirements: FR-7.1. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md). Builds on [VOLUME-DISKS](volume-disks.md) part 3.

**Built.** Detach is `Runs::DetachWork`, `DetachChange` and `DetachPage`; the guest's part is `opw-volume-unmount --prove`, and the host's `VsphereDisks`. The owner approved the design on 2026-12-23, and [the detach hand test](../../runbooks/volume-detach-spike.md) passed the same day. No Detach has run on the real host yet: the first is to be of a throwaway volume (see [Hand tests](#hand-tests)).

## Owner decisions (owner, 2026-12-22)

- "the console detaches for you"
- "Two-step: Detach, then Delete"
- "Safe: `umount` errors block cleanly before any destructive action; Delete is idempotent."

## Approved (owner, 2026-12-23)

He was asked for his go-ahead on the design, put to him as: approval, but no typed name or code; not while a service uses the volume or the instance is off; it can be cancelled until the console starts taking the disk off; and the ESXi user's permission to remove disks, which counts for every instance on the host. He answered "yes".

That answers questions 1, 2, 4, 5 and 6 below as suggested. **Question 3 wasn't put to him: it is still a suggestion.** Nor was what question 6 says of the time after the disk starts coming off.

## Questions for the owner

| | Question | Suggested, and approved but for 3 |
|---|---|---|
| 1 | Does Detach ask for the volume's name or a new code? | No. Nothing is lost, and it still needs approval. |
| 2 | Can a Detach be started while the instance is off? | No: "Start db-1 first". The console can't unmount it there. |
| 3 | Can the console's own instance have a volume detached? | No. The console could take away its own data while it works. |
| 4 | Can a volume be detached while a service keeps its data on it? | No, as for Delete today. The service would start without its data. |
| 5 | May the console's ESXi user have the permission to take disks off? ESXi gives it for every VM on the host, not only for some. | Yes. Detach can't work without it. The console only ever takes off a volume's own disk, after an approval. |
| 6 | How long can a Detach be called off? | Until the console starts taking the disk off (the merge). Calling it off before that puts the volume back in use. After that it can only be finished, and other changes in its tenant wait until it is. The volume can be attached again afterwards. |

## Mockups

In `docs/mockups/console/`: `disks-detach.html`, `disks-detach-dialog.html`, `disks-detach-states.html`, `change-detach-waiting.html`, `change-detach-done.html`, `change-detach-stopped.html` and `change-detach-unfinished.html`. They use the Disks and change pages as approved, with no new screen.

**On the instance's Disks tab** ([INSTANCE-DISKS-TAB](instance-disks-tab.md), approved 2026-12-23), an attached volume's buttons are on its instance's page, and the main Disks page has them only for unattached volumes. So the tab's drawings replace these:

| Drawing here | Then |
|---|---|
| `disks-detach.html` | `instance-disks.html`, and `instance-disks-overview.html` for the main page |
| `disks-detach-dialog.html` | The same dialog, over the tab: `instance-disks-dialogs.html#detach` |
| `disks-detach-states.html`: attached, in use, off, the console's own, detaching, the permission | `instance-disks-states.html` and `instance-disks-dialogs.html#detach-permission` |
| `disks-detach-states.html`: unattached | Stays, on the main Disks page |
| The four `change-detach-*.html` | Stay |

`disks-detach-states.html` draws Grow on a volume of the console's own instance. The console refuses that today, so there "Runs the console" takes the place of both buttons, as the tab has it.

## Today

Only a volume attached to nothing can be deleted. For an attached one, Disks says "Can't delete yet: attached to db-1" in place of the button, and the form, the approval, the plan check and the apply refuse it. To delete one today: retire its instance, which keeps the volume unattached, then delete it.

## Why Terraform can't do it

1. **It deletes the file before it detaches the disk**, on every instance. This comes from the source of Terraform 1.17.3 and hasn't been seen in a real apply. The VM depends on the volume's `vsphere_virtual_disk`, and an update waits for the destroy of what it depended on (`internal/terraform/transform_destroy_edge.go`, line 213; `docs/destroying.md`, "`A update` on `B destroy`"). On a running VM, ESXi should refuse the delete, as it did a grow of a file in use (#142). On a VM that is off, the file may go while the VM still lists it.
2. **On an instance created from an image, it never detaches the disk.** The first hand test showed this on the real host (owner, 2026-12-22, #386). By the source of hashicorp/vsphere 2.12.0, the VM's `ovf_deploy` makes the provider skip `DiskDiffOperation` (`vsphere/resource_vsphere_virtual_machine.go`, line 1025), which labels a disk to be detached. It also matches that VM's disks by position, so a volume after the one taken off gets its uuid and key.

By the source, imported and moved instances have only the first problem.

## Detach

**On its instance's Disks tab,** an attached volume has Detach beside Grow, and on the main page "Can't delete yet" goes. Where it can't be detached, a short reason takes the button's place: "In use", "Start db-1 first" or "Runs the console". While its change is open, its row says Detaching.

**The files.** The instance's file is written without the volume, and `volumes_<instance>.tf` in the same root gains it, as in a Retire, with `prevent_destroy`. The resource's address doesn't change. The instance's file keeps `enable_disk_uuid = true`: without it, taking the last volume off would power the instance off.

**Terraform changes nothing in a Detach.** It only plans, to check. No plan that changes anything is ever applied.

### What the approval covers

One volume's disk, by its exact file and unit, off one instance, by its vSphere id, with the file kept.

It binds to the plan the owner saw, made while the disk is attached. That plan must hold **exactly one change:** an update of that VM whose `disk` list afterwards is the list before, minus this file. Every other disk is there once, with the same file, label, unit and size. Only what the provider fills in by position may shift: `uuid`, `key`, `device_address` and `storage_policy_id`. Anything else, of the VM or of any other resource, is refused when the change opens. The build tests this with the real plans of an instance created from an image, an imported one and a moved one.

### The order

| | Step | |
|---|---|---|
| 1 | **Wait** for CI and for runs in progress | See "Runs on the instance" |
| 2 | **Final checks,** under the root's lock, held to the end | The permission; no service's data on the volume; the disk, read fresh from vSphere; every other VM on the host, as one that has the file, or that the host can't describe, would keep the tenant waiting after the merge; not the console's own instance. Then a plan of the pull request **merged with main as it is now**, in the worker's own clone |
| 3 | **Close the folder underneath, unmount,** and prove that nothing holds the volume | Below |
| 4 | **Merge** | The root is held first, then GitHub is asked, as `merge_move!` does |
| 5 | **Prove it again,** read the disk again, and **take it off** | An instance that is off by now needs no proof, if this change had proven its unmount. Main is read once more right before the request: it must have the volume off the instance, and keep it |
| 6 | **Check the end** | See "When it is done" |

- **Work from elsewhere is found before the unmount.** If the plan in step 2 isn't the approved one, nothing is touched or merged, and the change waits for approval with the new plan, or says what must be finished first.
- **After the merge, no other change on main can stop the detach.** If someone pushes to main between steps 2 and 4, other resources may differ. They can only affect step 6, never step 5, as no plan is applied. What can stop it is listed below, each with its way on.
- **Why the merge comes first:** once merged, main says the volume is unattached, so no later change can attach it again unseen. The other way round, a crash between the two would leave main saying it is attached.

**From the hold until it is done:**

- **It can't be rejected.** `ChangeRequest#reject!` and `change_requests/_approve.html.erb` allow that today for a merged change that waits for approval; both refuse it for a Detach, as for a move. Rejected there, main would say unattached while the VM has the disk, and every plan of the root would be refused.
- **Every other change in the tenant is refused,** with the reason and a link: "Finish detaching logs from db-1 first". It takes the root's `RootHold`, as a move does, before GitHub is asked to merge. It lets go only when GitHub says it wasn't merged. Refresh plans still run.
- **No message advises applying main by hand,** which `refuse_volume_plan!` does today. On this root, that would try to change the VM's disks.

### Unmount, and prove it

`umount` can succeed while a container still uses the volume. A container has a mount namespace of its own, and its mount of the volume stays when the host's goes. Tried on a loop device: with the mount held in a private namespace, `umount` succeeded, an exclusive open of the device failed with "busy", and it worked once the holder was gone.

So `opw-volume-unmount`:

1. **Closes the folder underneath,** while the volume is still mounted over it. In a mount namespace of its own, it bind-mounts `/srv`, where `/srv/<name>` is the folder on the system disk itself. If that folder isn't empty, it stops there, still mounted, and names the folder to empty. Otherwise it makes it unwritable (`chattr +i`). The bind mount goes with that namespace, however the script ends. Nothing is ever unmounted recursively: that would take the live volume too.
2. Unmounts every mount of the label, and drops the fstab line, as today.
3. **Lists the mounts again and opens the device exclusively** (`O_EXCL`). The kernel refuses while the filesystem is mounted in any namespace, was unmounted lazily and is still in use, or anything has claimed the disk. This decides. It is done again once the fstab line is gone and systemd has read the file: a unit with `RequiresMountsFor=/srv/<name>` can mount the volume back in between. **It doesn't show a process that has the disk itself open without claiming it.** So the page says "logs isn't mounted anywhere on db-1 any more", not that nothing on db-1 holds it, as the mockups have it.
4. If refused, finds who holds it, by the device's `major:minor` in every `/proc/*/mountinfo`, and names the process, or its container from its cgroup. When an unmount fails, it names who has files open there. If nobody is found, it says so.
5. On any failure, the worker mounts the volume again and checks that it is.

**Why the folder is closed first:** `/srv/<name>` stays on the system disk. A write there after the unmount would go to the system disk unseen, and `opw-volume` then refuses a folder that isn't empty for ever. Closed before the unmount, there is no moment when that can happen. An app that still writes there gets an error. Tried here on ext4: the flag set through the bind mount holds once the volume is off, and the volume mounts there again with it set.

**The flag goes** when the volume is mounted there again, by a remount, a Reject or an Attach. `opw-volume` clears it the same way, through a bind mount, once the volume is mounted.

**Asked again.** Today the script refuses a volume that isn't mounted, when given the catalog's folders. It accepts one only when the worker says that this change unmounted it.

### Runs on the instance

A volumes run could mount the volume again, and a services or restart run could start a container that uses it. They have a queue of their own, beside the apply's.

- Before the unmount, the worker waits for queued and running ones: volumes, services (install, change, PostgreSQL's upgrade) and restarts. If they don't end in 30 minutes, it stops with nothing touched.
- From the unmount on, none of them starts on the instance: one that is started fails at once and says "Finish detaching logs from db-1 first" (`Runs::DetachBlock`). The change's own remount is the exception. **Backups, restores, checks and reads go on:** an unfinished Detach must not stop db-1's backups.
- **The block ends:** for a stop before the merge, once the volume is confirmed mounted again, or once the change is rejected. After the merge, once the Detach is done.
- Right before the detach, step 3's proof is made again. A mount found in between stops it.

### The disk and the request

**A VM "has the file"** when `[datastore1] volumes/<instance>/<name>.vmdk` is a disk's own file, or any parent in its backing chain, in the VM's current disks or in any of its snapshots. After a snapshot, the disk's own file is a new one (`<name>-000001.vmdk`), and the volume's file is only its parent. Compared by the disk's own file alone, the volume would look taken off while it is attached. Everything below uses this one meaning: finding the disk, "off already", the end, and other VMs.

- Found by its exact file, as above, never by position, label or unit alone. Read right before the request, on the approved VM.
- Refused when more than one disk has the file, when it is the system disk, when the disk has a parent, or when the VM has a snapshot. A snapshot is never "off already".
- `ReconfigVM_Task`, one device, operation `remove`, and **no file operation**. It carries the VM's `changeVersion`, for vSphere to refuse it if the VM changed since the read. A spec holds it equal to the hand test's `tf-config/test-rename/detach.xml`.
- Afterwards the VM is read again: that disk is gone, and every other disk is as it was.
- **An instance that is off** needs no proof in the guest: nothing runs there, and its fstab line is gone, so it starts without the volume. This is only for one that went off after an unmount this change proved, and it is read as off again right before the request. Otherwise it says "Start db-1 first, then try again". A Detach still isn't started on one that is off (question 2).
- **"Off already"** means that no VM on the host has the file. The worker reads every VM's disks and snapshots for it. A VM it can't read counts as one that may have it.

### When it is done

**The Detach ends once no VM on the host has the file.** "Has the file" is as defined above, parents and snapshots included. Nothing else keeps it open, and the hold goes with it.

The worker then makes one more plan. When it changes nothing, it is applied, which only saves what Terraform read. When it holds anything, or can't be made, that is ordinary drift: Instances shows it, as after any change, and it isn't applied.

If the file is on no VM and not on the datastore either, the Detach ends too, and says so: "logs is off db-1, but its file is gone. Delete it on Disks." Until that Delete, every plan of the root is refused, as it would create the volume again empty. That Delete ends well, as below.

### What the change records

`detach_step`, set before each act: `unmounting`, `unmounted`, `merging`, `detaching`, `detached`. `merging` is set with the hold, before GitHub is asked to merge. The merge itself is recorded as today. The page goes by these, never by a guess; Try again and Reject by these and by what GitHub says.

### Try again and Reject

Detach has its own. Today's Try again (`plan_again!`, then `recover_merge`) ends an approved, unmerged change for good, and today's Reject doesn't know of the unmount.

**Both always ask GitHub first whether the pull request is merged,** whatever the step, a Reject while the change waits for approval included. The console's own merge may have lost its answer, or someone may have merged it by hand on GitHub. **If GitHub can't be reached, nothing is done yet,** and the page says so: "GitHub can't be reached. Nothing was done. Try again later."

| | Not merged | Merged |
|---|---|---|
| **Try again** | Mounts the volume again if this change unmounted it, checks everything again, and **waits for a new approval** | Goes on from step 5. **The approval still stands** |
| **Reject** | **Closes the pull request first, and confirms with GitHub that it is closed and not merged.** Only then does it mount the volume again, if this change unmounted it, clear the folder's flag, and end the change | Isn't done: "It has started, so it can only be finished." |

- **Found merged,** at any step: the worker records the merge and takes the hold, and from then on only Try again is offered. Try again unmounts the volume first, with the same proof, if this change never did, or mounted it again. If another change holds the root, it waits for that one. If no approval stands, as when it was merged by hand while it waited, vSphere is asked first. When no VM has the file, the change is done. Otherwise the owner is asked to approve taking this disk off this VM, before anything is touched. That needs no clean plan, as none is applied, but main must have the volume off the instance and still keep it.
- **Why Reject closes the pull request first:** closed, it can't be merged by hand while the volume is being mounted again. If it can't be closed, or its state can't be confirmed, nothing else is done, and Reject can be pressed again.
- **An old approval doesn't count again before the merge.** That is how every other change works today: tried again, it is planned again and approved again. After the merge it does count. It covers that disk and that VM, and there is no other way on.
- **Reject is offered at every stop before the merge,** and runs on the worker, as it may have to reach the instance.
- **As built, Reject mounts the volume with the volumes run,** a run of its own started as the change ends, whether or not db-1 can be reached. Most stops have mounted it again already, and then there is nothing to do.
- **If db-1 can't be reached to mount it again,** Reject still ends the change. The page says that logs is still attached, but not mounted, and starts the volumes run, which has Retry. So a broken instance never keeps an unmerged Detach open.
- If the pull request was closed on GitHub or can't merge, the volume is mounted again, and the change ends.

### Where it can stop

**Before the merge.** Main is unchanged, and the tenant isn't held. Each has Try again and Reject.

| Stops at | What is true then | The page says |
|---|---|---|
| CI, a run in progress, a final check | Nothing was touched | The reason. "Nothing was done." |
| Main has something else waiting | Nothing was touched | "Finish the other change first", or the new plan to approve |
| The folder underneath isn't empty | Nothing was unmounted | "logs is still attached to db-1", and "Empty /srv/logs on the system disk first", with how in the log |
| The unmount fails, or something still holds the volume | Attached, and mounted again | "logs is still attached to db-1", and who uses it |
| Mounting it again fails | Attached, not mounted | "logs is still attached to db-1, but not mounted." |
| CI or the merge, after the unmount | Attached, and mounted again | "logs is still attached to db-1", and the reason |
| The worker dies between the unmount and the merge | Attached, perhaps not mounted. Perhaps merged | "logs may not be mounted on db-1." |

**After the merge.** The tenant is held, and only Try again is offered. Each row has a way to end.

| Stops at | What is true then | The page says | How it ends |
|---|---|---|---|
| Something holds the volume again | Unmounted by this change, still on the VM | "logs is still on db-1", and who uses it | Stop that, then Try again |
| db-1 runs, but can't be reached: SSH broken, or it hangs or won't finish starting | Still on the VM | "logs is unmounted, but still on db-1. Fix or turn off db-1, then try again." | Either one. Off, it needs no proof |
| db-1 won't start, and is off | Still on the VM | Nothing, when this change had unmounted it: it doesn't stop here. Else "Start db-1 first, then try again." | The disk is taken off. Else start it, or take the disk off in ESXi, then Try again. A proof counts until the volume is to be mounted again, or a later proof finds something holding it. A suspended instance isn't off |
| It is the console's own instance, merged by hand | Still on the VM | "db-1 runs the console: take logs off it in ESXi, then try again." | It ends once no VM has it |
| vSphere can't describe a VM | Off db-1, but that VM may have it | "vSphere can't say which disks web-9 has. Look at that in ESXi, then try again." | Try again, once it can |
| vSphere denies the permission | Still on the VM, and mounted again | See [Permission](#permission) | Add the permission, then Try again |
| vSphere refuses for another reason, or can't be reached | Still on the VM | "logs is unmounted, but still on db-1", and its reason | Try again |
| db-1 has a snapshot, taken before or after the merge | Still on the VM, its file now a parent in the chain | "Remove db-1's snapshot in ESXi, then try again." | Try again |
| The worker dies during or after the detach | On or off | "logs may still be on db-1." | Try again reads it |
| The VM is gone | No VM has the file | Nothing: it ends as done | It ends |
| Another VM has the instance's name now, with this disk | On that VM | "db-1 was made again outside the console. logs is at SCSI unit 4 there." It waits for approval, for that VM and unit, and unmounts it anew. The same when only the unit changed | Approve it |
| A VM of another name has the disk | On that VM | "web-9 has logs now. Take it off there in ESXi, then try again." | It ends once no VM has it |
| The file is gone | No VM has it | "logs is off db-1, but its file is gone. Delete it on Disks." | It ends |
| Its system disk, or anything else of it, was changed in ESXi | Off the VM | Nothing: it ends as done | It ends, and Instances shows the rest |
| The last plan can't be made | Off the VM | Nothing: it ends as done, and the log says so | It ends |

"Nothing changed" is said only when nothing was touched: one of several mounts may have come off and been put back.

### Permission

`VirtualMachine.Config.RemoveDisk` (Virtual machine › Change Configuration › Remove disk), for the vSphere integration's account. **It covers every VM on the host:** a standalone ESXi host has no folders to limit it to. The integration's Test checks for it and names it. Without it in the last Test, Detach's dialog says what to add in place of its button, and the worker checks again in step 2.

**The console's role has it already** (owner, 2026-12-23). The detach hand test, run as the console's own user, took the disk off. A first try had signed in as another user and was refused.

**What the owner's host answers** (ESXi 7.0.3, the detach hand test): it can't be asked for the session. `HasPrivilegeOnEntity` on the root folder gives HTTP 500, "The operation is not supported on the object." The integration's Test has a way round that already (`Integrations::Checks::Vsphere#role_privileges`): it reads the roles granted to the account on the root folder. The worker's check in step 2 uses the Test's own code.

**The Test finds the way** (2026-12-23). ESXi host's Test tries the ways of reading it, changes nothing on the host, and says which one worked and whether the privilege is held:

1. This session's own role on an instance (`effectiveRole`, with what the host's `roleList` says that role holds). It counts a role given to a group. It is trusted only when it agrees that the account has what the rest of the Test found. When the two differ on this privilege itself, the Test can't tell.
2. Otherwise, the way the rest of the Test was read: the account's privileges, the session's, or the roles granted to the account. The last can't tell when only a group has the privilege.

A missing privilege, or no answer, doesn't fail the Test: only Detach needs it. Step 2 asks again the way the last passing Test saw work, on the instance itself (`Integrations::RemoveDisk`, `Checks::Vsphere#remove_disk?`). Whether `effectiveRole` works on the owner's host isn't known until he presses Test.

**When no way can tell** (our proposal, not the owner's decision):

- **Step 2 goes on.** The host's answer to the request itself, in step 5, is the last word.
- **If the host denies it, nothing was taken off.** The worker mounts the volume again and opens the folder, so db-1 has its data back. The page says "logs is still attached to db-1. The console's ESXi user needs the permission to remove disks: add it, then try again." The log names it as ESXi does. It is merged by then, so the tenant stays held, and Try again unmounts the volume again, with the same proof, and goes on.

**Not used:** sending the real request with an outdated `changeVersion` to see whether it is denied. It leans on the host refusing it.

### Chosen while designing

- **Attach and Add never put a volume ahead of another** on an instance created from an image. They take the first free unit after the last one used. Today they take the lowest free one. After detaching the first of two volumes, that is ahead of the other, and the plan check refuses it (`added_ahead`), as Terraform would change the wrong disk. So a gap isn't reused while a later volume is attached. An instance has 14 units; when none is left after the last, Attach says so, and detaching the last volume frees its unit.
- **A detached volume says "From db-1"** on Disks, and a retired instance's says "From web-old, retired", as today. The word goes by whether the instance is still there.
- **The folder is made unwritable,** not removed: a container that starts again would make a missing folder itself, and fill the system disk.
- **An old approval doesn't count again** before the merge, as for every other change.

## Delete

Only for an unattached volume, with the name typed and a new code, as today. The plan check still refuses to delete a file any VM in the root has at that moment. The code for deleting an attached volume (the unmount in Delete's sequence, `attached_delete`, `put_back_words`) goes once no such change is open.

**Built: it is safe to repeat.** What it did before is from the code and the provider's source (`vsphere/resource_vsphere_virtual_disk.go`):

| Tried again after | Before | Now |
|---|---|---|
| The worker died after the approval, before the merge | **Ends for good.** `recover_merge` closes the pull request and asks for a new Delete, with its name and code | Asks GitHub. Not merged: checks again, and waits for approval only if the plan changed. Merged: goes on |
| It was merged, not applied | Works | Nothing |
| The file was deleted, but Terraform's state wasn't saved | **Stuck.** The next plan finds the file gone and has nothing to delete, which `refuse_volume_plan!` refuses. Main has no volume either, so every try ends the same | Done |
| The file was removed by hand before the Delete | **Stuck.** Refused the same way. Every other plan of the root is refused too, as it would create the volume again empty | Done, after its merge |
| The file goes between the plan and the apply | The provider reports an error | Try again finds it gone, and is done |
| It had finished | "The volume is gone", as a failure | Done, saying it was deleted already |

**"Done" with nothing to delete needs all three:** the commit doesn't declare the volume, Terraform's refreshed state doesn't have it, and the datastore has neither the file nor its data (`<name>-flat.vmdk`), as the host says of that very folder. If the file is there but Terraform doesn't know it, the Delete stops and says so. The worker never deletes a file itself.

**When it goes on by itself:** Try again plans it again. If nothing is merged yet and the plan is the one approved, or the volume is gone and the plan does nothing else, a new apply run starts with the approval it has, and checks everything again. Otherwise the new plan waits for approval, as for any other change. One that is merged but not applied, with its volume still there, waits too. **When main has changed since the approval and nothing is merged, it ends,** and is asked for again: its own commit's plan would undo what was applied since.

## Options considered

Written before the hand tests. The owner chose the fourth, as two steps.

An option had to solve the first problem for every instance, and the second for one created from an image.

| Option | How | Solves | What it needs |
|---|---|---|---|
| **Detach in one apply, delete the file in a second** | The first change takes the disk off the instance and keeps the file, unattached, in a volumes file. The second is today's Delete of an unattached volume. | The first | Two applies, under one approval or two. If the second fails, the volume is left unattached, which the console handles already. |
| **`create_before_destroy` on the volume** | Terraform then updates the VM before it destroys the file (`transform_destroy_cbd.go`, line 99). | The first | The setting in every generated file with a volume, applied before the Delete: a destroy reads it from state, not from the file. One apply. |
| **Drop `ovf_path` from the instance's file first** | The provider then sees no `ovf_deploy` and labels the disk itself. | The second only: it needs one of the two above as well | A real plan showing that dropping it changes nothing and that the disk is then labelled. #239's step 6 suggests so, but `ignore_changes` may still pass `ovf_deploy` on from state. Rebuild reads the image from the file, so it would need it from somewhere else. |
| **The worker detaches the disk through vSphere** | After the unmount, the worker removes the disk from the VM (`ReconfigVM_Task`, keeping the file). Terraform then only deletes the file. | Both | Virtual machine › Change Configuration › Remove disk, checked by the vSphere integration's Test. What the approval binds to, since the plan changes once the disk is off. Putting the disk back when a later step fails. |
| **Delete only when the instance is rebuilt or retired without it** | Retire works today. Rebuild would gain a way to leave a volume off the new VM, and the file is deleted afterwards, as an unattached one. | Both | Downtime and a new system disk for a rebuild. Its plan check, which refuses a volume left off, would have to allow the chosen one. |

By the source, only the rebuild or retire needs a restart, and only the worker's detach may need a new permission.

## Hand tests

[The runbook](../../runbooks/rename-and-volume-delete-spike.md) runs it on a throwaway VM made by the real `modules/vm`, with local state, in one session with [INSTANCE-RENAME](instance-rename.md)'s spikes. Its steps, and what each settles:

| Step | What it does | What it settles |
|---|---|---|
| `plans` | Plans taking the volume off the VM with the image in its file, then without. Nothing is applied | Whether the second problem is real, and whether dropping `ovf_path` changes nothing and solves it |
| `together` | Deletes the disk and its file in one apply, the VM running | The first problem: expected, the file goes first and ESXi's lock refuses it, with nothing changed |
| `two` | Takes the disk off in one apply, deletes the file in a second | Two applies |
| `cbd` | Sets `create_before_destroy` in an apply of its own, then deletes both in one | Whether that setting reaches the state by itself, and one apply |
| `by-hand` | Only when `plans` says Terraform can't detach the disk: the owner takes it off in ESXi, then Terraform deletes the file | The worker detaching it through vSphere |

An imported or moved instance isn't tried: by the source, it behaves as one without `ovf_path`. **The VM stays running for every delete:** ESXi's lock is what protects the file.

**The results** (owner, 2026-12-22, on [#386](https://github.com/hostilecity/op-works/issues/386), Debian 13, Terraform 1.17.3, an instance created from an image): Terraform can't detach the volume. With the disk taken off by hand in ESXi and its file kept, Terraform had nothing to do on the VM, and then deleted the file.

**The second,** [the detach hand test](../../runbooks/volume-detach-spike.md), tries the detach through the API as the console's user, attaching the volume again, and a repeated delete. If it shows something else than this spec expects, the spec changes first.

**Its results** (owner, 2026-12-23, on [#386](https://github.com/hostilecity/op-works/issues/386), ESXi 7.0.3, Terraform 1.17.3, Debian 13): it passed. The host took the disk off a running VM, asked as the console's user. The VM didn't restart, and its other volume stayed mounted. With the volume out of the VM's file, Terraform had nothing to do. Attached again, the volume had its data, and a second plan was empty. The file was then deleted, and deleting it again had nothing to do.

**What neither covers, and how the build proves it:**

| Not covered | Proof |
|---|---|
| A volume still held in another mount namespace | A CI test of the real script, as root on the runner itself, not in its container: a loop device with ext4, mounted, and held by `unshare --mount --propagation private`. The host's `umount` succeeds; the script must refuse, name the holder and leave the volume mounted. Once the holder ends, it must pass. Then, on the first real use: a throwaway volume with a running container that mounts it, where Detach must stop and name the container. Do it twice on an instance with two volumes: once for the last, and once for the first, whose place in the list the other then takes. |
| The unwritable folder | The same CI test: a folder with a file in it stops the script before the unmount; an empty one refuses a write from the moment the volume is off; `opw-volume` mounts there again and clears the flag; and no bind mount is left, on success or failure |
| An imported or moved instance | Specs with their real plans, and a throwaway volume on the first such instance, before one that matters |

## What the build changes in today's code

Beside the new steps, places that know only moves or only today's volume changes:

- `ApplyJob#refuse_held!` lets a move's own changes through, and must let a Detach's own Try again through.
- `RootHold#words`, `hold_refusal` ("resume or finish it first") and `BlocksSetting` ("Finish the move under way") name the Detach when it holds the root.
- `ChangeRequest.open_volume_change` counts `volume_detach`, so no other volume change or Grow filesystem starts on the instance.
- **The Disks row says Detaching from the open change,** not from the volume's own record: a Refresh after the merge finds main saying it is unattached, and would offer Attach and Delete.
- `reject!` and `_approve.html.erb`: as above.

## What the build changes in the documents

- [ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md) and [ADR 0017](../../decisions/0017-persistent-volumes.md): their proposed amendments become as built.
- `docs/requirements.md`: **FR-7.1** (Detach; Delete for an unattached volume only), the "Git is the source of truth" principle (the exception), and **NFR-1**: "On the VM account, `VirtualMachine.Config.RemoveDisk`, to detach a volume. ESXi grants it for every VM on the host; the worker uses it only for a volume's own disk, found by its file, in an approved and merged Detach (ADR 0017)."
- [change-steps.md](change-steps.md): Detach's steps (Unmount logs; Detach logs), and the note on deleting an attached volume goes.
- [volume-disks.md](volume-disks.md): Delete of an attached volume, the unit an Attach takes, and the integration's Test.
- [console-setup.md](../../runbooks/console-setup.md): the permission.

## Acceptance criteria

- The owner has approved the design (2026-12-23) and answered question 3, and both hand tests' results are on the issue.
- Detach takes a volume off its instance and keeps its file, with the instance running and every other disk as it was. Afterwards it can be attached again with its data, or deleted.
- **After the unmount, nothing holds the device in any mount namespace,** proven before the merge and again right before the detach. Otherwise the volume is mounted again and nothing is merged or taken off. The CI test above passes.
- A failed unmount leaves main, the VM and Terraform's state unchanged, and the volume mounted.
- From the moment the volume is unmounted, nothing can write to `/srv/<name>` on the system disk. A folder that isn't empty stops it before the unmount. An Attach mounts there again.
- Try again and Reject ask GitHub at every step. Specs: merged by hand while it waits for approval, and after a stop; merged between Reject's question and its close; GitHub not reachable, where nothing is done.
- Every stop before the merge can be rejected, which leaves the volume mounted and the folder as it was, or says that it couldn't.
- Other work waiting in the tenant is found before the unmount.
- After the merge, the change can't be rejected, and no other change of the tenant starts. No volumes, services or restart run starts on the instance; its backups go on.
- No state after the merge is without an end. Among its specs: a snapshot taken after the merge, where the disk's own file is `<name>-000001.vmdk` and the Detach must neither end nor send its request; the volume's file only in a snapshot of another VM; an instance that won't start, one with SSH broken, the file gone, the VM gone, a VM with another id, and a system disk changed in ESXi.
- Every row of "Where it can stop" has a spec, with the worker killed after each `detach_step`, and Try again finishes each.
- The request never names a file operation. It is refused for two disks with the file, the system disk, a snapshot, another VM than the approved one, or a missing permission.
- The approved plan is refused when any other disk's file, label, unit or size differs, or anything else changes.
- Every row of the Delete table has a spec. Deleting a file a VM has stays refused.
- An instance created from an image, an imported one and a moved one each have specs, with one volume and with another after it.
- The reason on Disks goes. The integration's Test names the permission.
