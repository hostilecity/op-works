# VOLUME-DELETE-ATTACHED: detach a volume, then delete it

Implementation details for the GitHub issue with this key. Requirements: FR-7.1. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md). Builds on [VOLUME-DISKS](volume-disks.md) part 3.

**Not built.** The build waits for the owner's approval of the mockups and his answers below, and for the results of [the detach hand test](../../runbooks/volume-detach-spike.md).

## Owner decisions (owner, 2026-12-22)

- "the console detaches for you"
- "Two-step: Detach, then Delete"
- "Safe: `umount` errors block cleanly before any destructive action; Delete is idempotent."

## Questions for the owner

None is answered yet. The mockups and the text below follow the suggestions.

| | Question | Suggested |
|---|---|---|
| 1 | Does Detach ask for the volume's name or a new code? | No. Nothing is lost, and it still needs approval. |
| 2 | Can a volume be detached while its instance is off? | No: "Start db-1 first". The console can't unmount it there. |
| 3 | Can the console's own instance have a volume detached? | No. The console could take away its own data while it works. |
| 4 | Can a volume be detached while a service keeps its data on it? | No, as for Delete today. The service would start without its data. |
| 5 | May the console's ESXi user have the permission to take disks off? ESXi gives it for every VM on the host, not only for some. | Yes. Detach can't work without it. The console only ever takes off a volume's own disk, after an approval. |
| 6 | Once the disk is being taken off, can the change still be called off? | No. It can only be finished, and other changes in its tenant wait until it is. The volume can be attached again afterwards. |

## Mockups

In `docs/mockups/console/`: `disks-detach.html`, `disks-detach-dialog.html`, `disks-detach-states.html`, `change-detach-waiting.html`, `change-detach-done.html`, `change-detach-stopped.html` and `change-detach-unfinished.html`. They use the Disks and change pages as approved, with no new screen.

## Today

Only a volume attached to nothing can be deleted. For an attached one, Disks says "Can't delete yet: attached to db-1" in place of the button, and the form, the approval, the plan check and the apply refuse it. To delete one today: retire its instance, which keeps the volume unattached, then delete it.

## Why Terraform can't do it

1. **It deletes the file before it detaches the disk**, on every instance. This comes from the source of Terraform 1.17.3 and hasn't been seen in a real apply. The VM depends on the volume's `vsphere_virtual_disk`, and an update waits for the destroy of what it depended on (`internal/terraform/transform_destroy_edge.go`, line 213; `docs/destroying.md`, "`A update` on `B destroy`"). On a running VM, ESXi should refuse the delete, as it did a grow of a file in use (#142). On a VM that is off, the file may go while the VM still lists it.
2. **On an instance created from an image, it never detaches the disk.** The first hand test showed this on the real host (owner, 2026-12-22, #386). By the source of hashicorp/vsphere 2.12.0, the VM's `ovf_deploy` makes the provider skip `DiskDiffOperation` (`vsphere/resource_vsphere_virtual_machine.go`, line 1025), which labels a disk to be detached. It also matches that VM's disks by position, so a volume after the one taken off gets its uuid and key.

By the source, imported and moved instances have only the first problem.

## Detach

**On Disks,** an attached volume has Detach where Delete was, and "Can't delete yet" goes. Where it can't be detached, a short reason takes the button's place: "In use", "Start db-1 first" or "Runs the console". While its change is open, its row says Detaching.

**The files.** The instance's file is written without the volume, and `volumes_<instance>.tf` in the same root gains it, as in a Retire, with `prevent_destroy`. The resource's address doesn't change. The instance's file keeps `enable_disk_uuid = true`: without it, taking the last volume off would power the instance off.

**Terraform changes nothing in a Detach.** It only plans, to check. No plan that changes anything is ever applied.

### What the approval covers

One volume's disk, by its exact file and unit, off one instance, by its vSphere id, with the file kept.

It binds to the plan the owner saw, made while the disk is attached. That plan must hold **exactly one change:** an update of that VM whose `disk` list afterwards is the list before, minus this file. Every other disk is there once, with the same file, label, unit and size. Only what the provider fills in by position may shift: `uuid`, `key`, `device_address` and `storage_policy_id`. Anything else, of the VM or of any other resource, is refused when the change opens. The build tests this with the real plans of an instance created from an image, an imported one and a moved one.

### The order

| | Step | |
|---|---|---|
| 1 | **Wait** for CI and for runs in progress | See "Runs on the instance" |
| 2 | **Final checks,** under the root's lock, held to the end | The permission; no service's data on the volume; the disk, read fresh from vSphere. Then a plan of the pull request **merged with main as it is now**, in the worker's own clone |
| 3 | **Unmount,** and prove that nothing holds the volume | Below |
| 4 | **Merge** | The root is held from here, in the merge's own transaction |
| 5 | **Prove it again,** read the disk again, and **take it off** | |
| 6 | **Check the end** | See "When it is done" |

- **Work from elsewhere is found before the unmount.** If the plan in step 2 isn't the approved one, nothing is touched or merged, and the change waits for approval with the new plan, or says what must be finished first.
- **After the merge, nothing else can stop the detach.** If someone pushes to main between steps 2 and 4, other resources may differ. They can only affect step 6, never step 5, as no plan is applied. Only the volume or its VM being different stops step 5.
- **Why the merge comes first:** once merged, main says the volume is unattached, so no later change can attach it again unseen. The other way round, a crash between the two would leave main saying it is attached.

**From the merge until it is done:**

- **It can't be rejected.** `ChangeRequest#reject!` and `change_requests/_approve.html.erb` allow that today for a merged change that waits for approval; both refuse it for a Detach, as for a move. Rejected there, main would say unattached while the VM has the disk, and every plan of the root would be refused.
- **Every other change in the tenant is refused,** with the reason and a link: "Finish detaching logs from db-1 first". It takes the root's `RootHold`, as a move does. Refresh plans still run.
- **No message advises applying main by hand,** which `refuse_volume_plan!` does today. On this root, that would try to change the VM's disks.

### Unmount, and prove it

`umount` can succeed while a container still uses the volume. A container has a mount namespace of its own, and its mount of the volume stays when the host's goes. Tried on a loop device: with the mount held in a private namespace, `umount` succeeded, an exclusive open of the device failed with "busy", and it worked once the holder was gone.

So `opw-volume-unmount`:

1. Unmounts every mount of the label, and drops the fstab line, as today.
2. **Opens the device exclusively** (`O_EXCL`). The kernel refuses while the filesystem is mounted in any namespace, or anything else has claimed the disk. This decides.
3. If refused, finds who holds it, by the device's `major:minor` in every `/proc/*/mountinfo`, and names the process, or its container from its cgroup. When an unmount fails, it names who has files open there. If nobody is found, it says so.
4. On any failure, the worker mounts the volume again, checks that it is, and stops.

**The folder.** `/srv/<name>` stays on the system disk. An app could fill it unseen, and a later Attach then refuses a folder that isn't empty (`opw-volume`). So once the volume is free, the script makes the empty folder unwritable (`chattr +i`). An app that still writes there gets an error. `opw-volume` clears that before it mounts, so an Attach or a remount works. If the folder isn't empty once unmounted, that is a failure as above.

**Asked again.** Today the script refuses a volume that isn't mounted, when given the catalog's folders. It accepts one only when the worker says that this change unmounted it.

### Runs on the instance

A volumes run could mount the volume again, and a services run could start a container that uses it. Both have a queue of their own, beside the apply's.

- Before the unmount, the worker waits for queued and running runs that change the instance: volumes, services, restarts, restores, upgrades, backups and maintenance. If they don't end in 30 minutes, it stops with nothing touched.
- From the unmount until it is done, none of these starts on the instance. The change's own remount is the exception.
- Right before the detach, step 3's proof is made again. A mount found in between stops it.

### The disk and the request

- Found by its exact file, `[datastore1] volumes/<instance>/<name>.vmdk`, never by position, label or unit alone. Read right before the request, on the VM with the instance's name and the approved id.
- Refused when more than one disk has the file, when it is the system disk, when the disk has a parent, or when the VM has a snapshot.
- `ReconfigVM_Task`, one device, operation `remove`, and **no file operation**. It carries the VM's `changeVersion`, for vSphere to refuse it if the VM changed since the read. A spec holds it equal to the hand test's `tf-config/test-rename/detach.xml`.
- Afterwards the VM is read again: that disk is gone, and every other disk is as it was.
- **"Off already"** needs all three: this VM doesn't have the disk, no other VM on the host has the file, and the file is on the datastore.

### When it is done

1. The VM doesn't have the disk, no other VM has the file, and the file is on the datastore.
2. A new plan has nothing for this volume, and nothing for that VM's disks.

**Anything else in that plan is ordinary drift.** The Detach ends as done, and Instances shows the rest, as after any change. The hold goes. Waiting for an empty plan could wait for ever, if something else about the instance had changed. When the plan is empty, it is applied, which only saves what Terraform read; otherwise the next change's apply does that.

### What the change records

`detach_step`, set before each act: `unmounting`, `unmounted`, `merging`, `detaching`, `detached`. The merge itself is recorded as today. The page and Try again go by these, never by a guess.

### Try again

Detach has a Try again of its own. Today's (`plan_again!`, then `recover_merge`) ends an approved, unmerged change for good.

1. **It asks GitHub whether the pull request is merged.** The answer may have been lost.
2. **Not merged:** it mounts the volume again if the change unmounted it, then starts from step 1.
3. **Merged:** it goes on from step 5, or from step 6 when the disk is off already.

**A new approval is needed only before the merge,** when the plan in step 2 isn't the one approved. Otherwise the approval still stands, as it covers that disk alone. If the pull request was closed or can't merge, the volume is mounted again, and the change ends.

### Where it can stop

| Stops at | What is true then | The page says | Try again |
|---|---|---|---|
| CI, a run in progress, a final check | Nothing was touched | The reason. "Nothing was done." | From the start |
| Main has something else waiting | Nothing was touched | "Finish the other change first", or the new plan to approve | From the start |
| The unmount fails, or something still holds the volume | Attached, and mounted again. Main is unchanged | "logs is still attached to db-1", and who uses it | From the start |
| Mounting it again fails too | Attached, not mounted. Main is unchanged | "logs is still attached to db-1, but not mounted." | Mounts it, then from the start |
| CI or the merge, after the unmount | Mounted again. Main is unchanged | "logs is still attached to db-1", and the reason | From the start |
| The worker dies between the unmount and the merge | Attached, perhaps not mounted. Perhaps merged | "logs may not be mounted on db-1." | Asks GitHub, then as above |
| After the merge: something holds it again, or vSphere refuses or can't be reached | Merged, unmounted, still on the VM | "logs is unmounted, but still on db-1", the reason, and that other changes in the tenant wait | From the detach |
| The worker dies during or after the detach | Merged. The disk is on or off | "logs may still be on db-1." | Reads the VM, then goes on |
| The file isn't on the datastore, or another VM has it | Merged | Which, and nothing is done | Reads it again |
| The last check can't be made | Merged, and the disk is off | "logs is off db-1. The last check didn't finish." | Checks again |

"Nothing changed" is said only when nothing was touched: one of several mounts may have come off and been put back.

### Permission

`VirtualMachine.Config.RemoveDisk` (Virtual machine › Change Configuration › Remove disk), for the vSphere integration's account. **It covers every VM on the host:** a standalone ESXi host has no folders to limit it to. The integration's Test checks for it and names it. Without it in the last Test, Detach's dialog says what to add in place of its button, and the worker checks again in step 2.

### Chosen while designing

- **Attach and Add never put a volume ahead of another** on an instance created from an image. They take the first free unit after the last one used. Today they take the lowest free one. After detaching the first of two volumes, that is ahead of the other, and the plan check refuses it (`added_ahead`), as Terraform would change the wrong disk. So a gap isn't reused while a later volume is attached. An instance has 14 units; when none is left after the last, Attach says so, and detaching the last volume frees its unit.
- **A detached volume says "From db-1"** on Disks, and a retired instance's says "From web-old, retired", as today. The word goes by whether the instance is still there.
- **The unwritable folder,** rather than removing it: a container that starts again would make a missing folder itself, and fill the system disk.

## Delete

Only for an unattached volume, with the name typed and a new code, as today. The plan check still refuses to delete a file any VM in the root has at that moment. The code for deleting an attached volume (the unmount in Delete's sequence, `attached_delete`, `put_back_words`) goes once no such change is open.

**It isn't idempotent today.** From the code and the provider's source (`vsphere/resource_vsphere_virtual_disk.go`):

| Tried again after | Today | To build |
|---|---|---|
| The worker died after the approval, before the merge | **Ends for good.** `recover_merge` closes the pull request and asks for a new Delete, with its name and code | Asks GitHub. Not merged: checks again, and waits for approval only if the plan changed. Merged: goes on |
| It was merged, not applied | Works | Nothing |
| The file was deleted, but Terraform's state wasn't saved | **Stuck.** The next plan finds the file gone and has nothing to delete, which `refuse_volume_plan!` refuses. Main has no volume either, so every try ends the same | Done |
| The file was removed by hand before the Delete | **Stuck.** Refused the same way. Every other plan of the root is refused too, as it would create the volume again empty | Done, after its merge |
| The file goes between the plan and the apply | The provider reports an error | Try again finds it gone, and is done |
| It had finished | "The volume is gone", as a failure | Done, saying it was deleted already |

**"Done" with nothing to delete needs all three:** the commit doesn't declare the volume, Terraform's refreshed state doesn't have it, and the datastore has no such file. If the file is there but Terraform doesn't know it, the Delete stops and says so. The worker never deletes a file itself.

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

**What neither covers, and how the build proves it:**

| Not covered | Proof |
|---|---|
| A volume still held in another mount namespace | A CI test of the real script, as root on the runner itself, not in its container: a loop device with ext4, mounted, and held by `unshare --mount --propagation private`. The host's `umount` succeeds; the script must refuse, name the holder and leave the volume mounted. Once the holder ends, it must pass. Then, on the first real use: a throwaway volume with a running container that mounts it, where Detach must stop and name the container |
| The unwritable folder | The same CI test: a write to the folder fails, and `opw-volume` mounts there again |
| An imported or moved instance | Specs with their real plans, and a throwaway volume on the first such instance, before one that matters |

## What the build changes in the documents

- [ADR 0001](../../decisions/0001-git-is-the-source-of-truth.md), [ADR 0003](../../decisions/0003-web-and-worker-split.md) and [ADR 0017](../../decisions/0017-persistent-volumes.md): their proposed amendments become as built.
- `docs/requirements.md`: **FR-7.1** (Detach; Delete for an unattached volume only), the "Git is the source of truth" principle (the exception), and **NFR-1**: "On the VM account, `VirtualMachine.Config.RemoveDisk`, to detach a volume. ESXi grants it for every VM on the host; the worker uses it only for a volume's own disk, found by its file, in an approved and merged Detach (ADR 0017)."
- [change-steps.md](change-steps.md): Detach's steps (Unmount logs; Detach logs), and the note on deleting an attached volume goes.
- [volume-disks.md](volume-disks.md): Delete of an attached volume, the unit an Attach takes, and the integration's Test.
- [console-setup.md](../../runbooks/console-setup.md): the permission.

## Acceptance criteria

- The owner has approved the mockups and answered the questions, and both hand tests' results are on the issue.
- Detach takes a volume off its instance and keeps its file, with the instance running and every other disk as it was. Afterwards it can be attached again with its data, or deleted.
- **After the unmount, nothing holds the device in any mount namespace,** proven before the merge and again right before the detach. Otherwise the volume is mounted again and nothing is merged or taken off. The CI test above passes.
- A failed unmount leaves main, the VM and Terraform's state unchanged, and the volume mounted.
- After the unmount, nothing can write to `/srv/<name>` on the system disk, and an Attach mounts there again.
- Other work waiting in the tenant is found before the unmount.
- After the merge, the change can't be rejected, no other change of the tenant or run on the instance starts, and nothing but the volume or its VM can stop the detach.
- Every row of "Where it can stop" has a spec, with the worker killed after each `detach_step`, and Try again finishes each. An instance that differs in something else doesn't keep it from ending.
- The request never names a file operation. It is refused for two disks with the file, the system disk, a snapshot, another VM than the approved one, or a missing permission.
- The approved plan is refused when any other disk's file, label, unit or size differs, or anything else changes.
- Every row of the Delete table has a spec. Deleting a file a VM has stays refused.
- An instance created from an image, an imported one and a moved one each have specs, with one volume and with another after it.
- The reason on Disks goes. The integration's Test names the permission.
