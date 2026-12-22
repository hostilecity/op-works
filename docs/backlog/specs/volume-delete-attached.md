# VOLUME-DELETE-ATTACHED: detach a volume, then delete it

Implementation details for the GitHub issue with this key. Requirements: FR-7.1. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md). Builds on [VOLUME-DISKS](volume-disks.md) part 3.

**Not built.** The build waits for two things: the owner's approval of the mockups, and the results of the detach hand test ([#412](https://github.com/hostilecity/op-works/pull/412), `docs/runbooks/volume-detach-spike.md`).

## Owner decisions (owner, 2026-12-22)

1. **"The console detaches for you."** The worker takes the disk off the instance through vSphere, keeping its file.
2. **"Two-step: Detach, then Delete."** Detach is an action and a change of its own. It leaves the volume unattached, as a retired instance's is. It can then be attached again or deleted.
3. **"Safe: `umount` errors block cleanly before any destructive action; Delete is idempotent."** A Detach whose unmount fails stops there, with nothing changed. Delete stays only for an unattached volume, and trying it again ends well.

## Mockups

In `docs/mockups/console/`: `disks-detach.html`, `disks-detach-dialog.html`, `disks-detach-states.html`, `change-detach-waiting.html`, `change-detach-done.html` and `change-detach-stopped.html`. They use the approved Disks and change pages, with no new screen.

## Questions for the owner

| | Question | Suggested, and drawn where it shows |
|---|---|---|
| 1 | Does Detach ask for the volume's name or a new code? | No. Nothing is lost, and it still needs approval. |
| 2 | Can a volume be detached while its instance is off? | No: "Start db-1 first". The console can't unmount it there, and the instance would still expect it at its next start. |
| 3 | Can the console's own instance have a volume detached? | No. The console could take away its own data while it works. |

## Today

Only a volume attached to nothing can be deleted. For an attached one, Disks says "Can't delete yet: attached to db-1" in place of the button, and the form, the approval, the plan check and the apply refuse it. To delete one today: retire its instance, which keeps the volume unattached, then delete it.

## Why

Read from the source of Terraform 1.17.3 and hashicorp/vsphere 2.12.0, the versions in use. Not yet seen in a real apply.

1. **Terraform deletes the file before it detaches the disk**, on every instance. The VM depends on the volume's `vsphere_virtual_disk`, and an update waits for the destroy of what it depended on (`internal/terraform/transform_destroy_edge.go`, line 213; `docs/destroying.md`, "`A update` on `B destroy`"). On a running VM, ESXi should refuse the delete, as it did a grow of a file in use (#142), after the merge and the unmount. On a VM that is off, the file may go while the VM still lists it, and the VM may not start again.
2. **On an instance created from an image, the disk is never detached.** Its file keeps `ovf_path`, so its VM has `ovf_deploy`, and the provider skips `DiskDiffOperation` (`vsphere/resource_vsphere_virtual_machine.go`, line 1025). That is what labels a disk to be detached `<remove, keep disk>` (`vsphere/internal/virtualdevice/virtual_machine_disk_subresource.go`, line 707), and the apply detaches only labelled disks (line 307). Terraform also matches that VM's disks by position, so a volume after the deleted one takes its uuid and key.

Imported and moved instances have only the first problem.

## Detach

**On Disks,** every attached volume has Detach where Delete was, and "Can't delete yet" goes. A volume a service keeps data on says "In use" instead, by the same check as Delete's today (`Volume.use_refusal`). While its change is open, its row says Detaching.

**The files.** The instance's file is written without the volume, and `volumes_<instance>.tf` in the same root gains it, as a Retire does, with `prevent_destroy`. The resource's address doesn't change. The instance's file keeps `enable_disk_uuid = true`: without it, taking the last volume off would power the instance off.

### What the approval covers

One volume, by its exact file, off one instance, by its vSphere id, with the file kept. Terraform changes nothing.

Terraform's plan changes once the disk is off, so there are two plans:

1. **The plan the owner approves,** made while the disk is still attached. It may hold one thing: an update of that instance's VM that changes its `disk` setting and no other. Any other change of any resource is refused. How that update reads differs between an instance created from an image and an imported one, so it is **never applied**. The approval binds to its fingerprint, the commit, the VM's id, and the volume's file and unit. The merged commit's plan must match it before the disk is taken off, as for any change.
2. **The plan after the detach.** It must change nothing at all. If it changes anything, nothing is applied and the change needs attention. An empty plan needs no second approval, as it does nothing.

### The order

| | Step | Why there |
|---|---|---|
| 1 | Final checks: CI, the permission, services, and the disk read from vSphere | Everything that can refuse does so before anything is touched |
| 2 | Unmount, and drop the fstab line | Before the merge, so a failure leaves main as it was |
| 3 | Merge, and plan the merged commit | |
| 4 | Read the disk again, then take it off | |
| 5 | Plan again: it must be empty. Apply it, which only saves what Terraform read | |

**The merge comes before the detach.** The console changes infrastructure only from merged commits (ADR 0001). It also makes every stop recoverable: once merged, main says the volume is unattached, so nothing can put the disk back, and Try again only goes forward. The other way round, a crash between the two would leave main saying it is attached. Any later change of the instance could then attach it again, and on an instance created from an image, that could be refused for good (Attach again, below).

### The disk and the request

- Found by its exact file, `[datastore1] volumes/<instance>/<name>.vmdk`, never by position, label or unit. Read fresh right before the request, on the VM whose name and id are the instance's.
- Refused when more than one disk has the file, when it is the system disk, when the disk has a parent, or when the VM has a snapshot.
- When no disk has it, the detach is done already, provided the file is on the datastore. If the file isn't there, the run stops and says so.
- `ReconfigVM_Task`, one device, operation `remove`, and **no file operation**, so the file is never asked to be deleted. It carries the VM's `changeVersion`, for vSphere to refuse it if the VM changed since the read. A spec holds it equal to the hand test's `tf-config/test-rename/detach.xml`.
- Afterwards the VM is read again: that disk is gone, every other disk is as it was, and the file is there.

### Where it can stop

| Stops at | What is true then | The page says | Try again |
|---|---|---|---|
| Final checks | Nothing was touched | Why | Checks again |
| The unmount | Attached, and main unchanged. The worker mounts the volumes again, in case one of several mounts came off | "logs is still attached to db-1. Nothing changed." and what the instance said | Unmounts again |
| CI or the merge, after the unmount | As above: mounted again by a run of its own, as today | The same, with the reason | From the start |
| The merged plan isn't the approved one | Merged, unmounted, still on the VM | "logs is unmounted, but still on db-1." It waits for approval | Goes on from the detach |
| vSphere refuses, or can't be reached | The same | The same, with vSphere's reason | Goes on from the detach |
| The worker dies during or after the detach | Merged. The disk is on or off | "logs may still be on db-1." | Reads the VM: takes it off, or finds it done |
| The last plan isn't empty | Merged and detached | "logs is detached. Something else is waiting to change." | Plans again, once that is applied |

Until the change is done, it holds the instance's file and the volumes file, so no Attach, Delete, Retire or Rebuild can start. Terraform never attaches the disk again by itself, as main no longer says it should.

### Attach again

Attach works as today, with one fix. It gives a volume the lowest free unit. On an instance created from an image, Terraform matches disks by position, so one put ahead of another would change the wrong disk, and the plan check refuses it (`added_ahead`). Detaching the first of two volumes makes exactly that gap. So Attach and Add take the first free unit **after the last one used** on such an instance, and say so when there is none.

### Permission

**Virtual machine › Change Configuration › Remove disk** (`VirtualMachine.Config.RemoveDisk`), for the vSphere integration's account. The integration's Test checks for it and names it. Without it in the last Test, Detach's dialog says what to add in place of its button, and the worker checks again before it unmounts. The build adds it to ADR 0003 and NFR-1.

## Delete

Only for an unattached volume, with the name typed and a new code, as today. The plan check still refuses to delete a file any VM in the root has at that moment. The code for deleting an attached volume (the unmount in Delete's sequence, `attached_delete`, `put_back_words`) goes once no such change is open.

**It isn't idempotent today.** From the code and the provider's source (hashicorp/vsphere 2.12.0, `resource_vsphere_virtual_disk.go`):

| Tried again after | Today | To build |
|---|---|---|
| It stopped before the merge, or before the apply | Works | Nothing |
| The file was deleted, but Terraform's state wasn't saved | **Stuck.** The next plan finds the file gone and has nothing to delete, which `refuse_volume_plan!` refuses. Main has no volume either, so every try ends the same | Done |
| The file was removed by hand before the Delete | **Stuck.** Refused the same way. Every other plan of the root is refused too, as it would create the volume again empty | Done, after its merge |
| The file goes between the plan and the apply | The provider reports an error | Try again finds it gone, and is done |
| It had finished | "The volume is gone", as a failure | Done, saying it was deleted already |

**"Done" with nothing to delete needs all three:** the commit doesn't declare the volume, Terraform's refreshed state doesn't have it, and the datastore has no such file. If the file is there but Terraform doesn't know it, the Delete stops and says so. The worker never deletes a file itself.

## Options considered

The owner chose the fourth, as two steps. An option had to solve the first problem for every instance, and the second for one created from an image.

| Option | How | Solves | What it needs |
|---|---|---|---|
| **Detach in one apply, delete the file in a second** | The first change takes the disk off the instance and keeps the file, unattached, in a volumes file. The second is today's Delete of an unattached volume. | The first | Two applies, under one approval or two. If the second fails, the volume is left unattached, which the console handles already. |
| **`create_before_destroy` on the volume** | Terraform then updates the VM before it destroys the file (`transform_destroy_cbd.go`, line 99). | The first | The setting in every generated file with a volume, applied before the Delete: a destroy reads it from state, not from the file. One apply. |
| **Drop `ovf_path` from the instance's file first** | The provider then sees no `ovf_deploy` and labels the disk itself. | The second only: it needs one of the two above as well | A real plan showing that dropping it changes nothing and that the disk is then labelled. #239's step 6 suggests so, but `ignore_changes` may still pass `ovf_deploy` on from state. Rebuild reads the image from the file, so it would need it from somewhere else. |
| **The worker detaches the disk through vSphere** | After the unmount, the worker removes the disk from the VM (`ReconfigVM_Task`, keeping the file). Terraform then only deletes the file. | Both | Virtual machine › Change Configuration › Remove disk, checked by the vSphere integration's Test. What the approval binds to, since the plan changes once the disk is off. Putting the disk back when a later step fails. |
| **Delete only when the instance is rebuilt or retired without it** | Retire works today. Rebuild would gain a way to leave a volume off the new VM, and the file is deleted afterwards, as an unattached one. | Both | Downtime and a new system disk for a rebuild. Its plan check, which refuses a volume left off, would have to allow the chosen one. |

By the source, only the rebuild or retire needs a restart, and only the worker's detach may need a new permission.

## Hand test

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

**Still to run:** the detach hand test (`docs/runbooks/volume-detach-spike.md`, #412), for the detach through the API as the console's user, attaching it again, and a repeated delete. If it shows something else than this spec expects, the spec changes first.

## Acceptance criteria

- The owner has approved the mockups, and both hand tests' results are on the issue.
- Detach takes a volume off its instance and keeps its file, with the instance running and every other disk as it was. Afterwards it can be attached again with its data, or deleted.
- An unmount that fails stops it with main, the VM and Terraform's state unchanged, and the volume mounted.
- Every row of "Where it can stop" has a spec, a worker that dies between the detach and the last plan included, and Try again finishes each.
- The request never names a file operation. It is refused for two disks with the file, the system disk, a snapshot, another VM of that name, or a missing permission.
- The approved plan and the plan after the detach are each refused when they hold anything else.
- Every row of the Delete table has a spec. Deleting a file a VM has stays refused.
- An instance created from an image, an imported one and a moved one each have specs, with one volume and with another after it.
- The reason on Disks goes. The integration's Test names the permission.
