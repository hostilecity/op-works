# VOLUME-DELETE-ATTACHED: delete a volume attached to an instance

Implementation details for the GitHub issue with this key. Requirements: FR-7.1. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md). Builds on [VOLUME-DISKS](volume-disks.md) part 3.

**The way to do it is the owner's choice and isn't made yet.** Run the hand test below first: it says which options work.

## Today

Only a volume attached to nothing can be deleted. For an attached one, Disks says "Can't delete yet: attached to db-1" in place of the button. The form and the approval refuse it, the plan check refuses it at propose and at apply, and the apply of one approved before that stops before it unmounts or merges anything. The one exception is a Delete merged already whose plan shows the volume on no instance: it still unmounts and applies, which is safe, since nothing has the file. One merged while an instance has the volume is refused: revert its pull request, refresh, then reject the change. That works only when nothing was touched: one that touched something can't be rejected, and is settled by hand. Every option but the last needs the worker's unmount, so it stays in the code.

To delete one today: retire its instance, which keeps the volume unattached, then delete it.

## Why

Read from the source of Terraform 1.17.3 and hashicorp/vsphere 2.12.0, the versions in use. Not yet seen in a real apply.

1. **Terraform deletes the file before it detaches the disk**, on every instance. The VM depends on the volume's `vsphere_virtual_disk`, and an update waits for the destroy of what it depended on (`internal/terraform/transform_destroy_edge.go`, line 213; `docs/destroying.md`, "`A update` on `B destroy`"). On a running VM, ESXi should refuse the delete, as it did a grow of a file in use (#142), after the merge and the unmount. On a VM that is off, the file may go while the VM still lists it, and the VM may not start again.
2. **On an instance created from an image, the disk is never detached.** Its file keeps `ovf_path`, so its VM has `ovf_deploy`, and the provider skips `DiskDiffOperation` (`vsphere/resource_vsphere_virtual_machine.go`, line 1025). That is what labels a disk to be detached `<remove, keep disk>` (`vsphere/internal/virtualdevice/virtual_machine_disk_subresource.go`, line 707), and the apply detaches only labelled disks (line 307). Terraform also matches that VM's disks by position, so a volume after the deleted one takes its uuid and key.

Imported and moved instances have only the first problem.

## Options

An option has to solve the first problem for every instance, and the second for one created from an image.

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

**Next:** the owner chose on 2026-12-22 that the worker detaches the disk, as a Detach of its own before the Delete. [Its runbook](../../runbooks/volume-detach-spike.md) tries that on a throwaway VM.

## Acceptance criteria

- The hand test's results are on the issue, and the owner has picked an option.
- Deleting an attached volume takes it off the VM, then deletes its file, whether the instance was created from an image, imported or moved. Every other disk stays as it was, and no step leaves a VM listing a file that is gone.
- The reason on Disks goes. The plan check still refuses deleting a file that a VM holds at that moment.
