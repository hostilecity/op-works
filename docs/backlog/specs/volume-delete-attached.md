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

About 45 minutes, on the throwaway VM of [the volumes spike](../../runbooks/volumes-spike.md) (`tf-config/test-volumes`, local state). Never on a real instance, and nothing you want to keep on the volume. Commit none of the edits, and post no `.tfplan`, state or raw plan JSON: they hold the vSphere password. **Keep the VM running for every step that deletes the file:** ESXi's lock is what protects it.

"The disk block" is the VM's second `disk` block; "the file resource" is `vsphere_virtual_disk.data`. To see a plan's disks:

```
terraform show -json x.tfplan | jq '.resource_changes[] | select(.type=="vsphere_virtual_machine") | {actions: .change.actions, before: [.change.before.disk[].label], after: [.change.after.disk[].label]}'
```

1. **Set up.** Follow the runbook's Setup and step 1. Set `enable_disk_uuid = true` on the VM and apply, so later plans don't carry that change. In ESXi's host client, the VM lists Hard disk 2.
2. **Is the disk detached with `ovf_deploy`?** Delete the disk block, keep the file resource, plan with `-out=x.tfplan` and look at its disks. Expected: `after` holds only `disk0`. Apply. Expected: the host client still lists Hard disk 2. Put the block back and plan. If it doesn't show "No changes", record what it shows, then destroy the VM alone and apply again.
3. **Without `ovf_path`.** In the VM, delete the `ovf_deploy` block and the `datacenter_id` line, and add `ovf_deploy` and `datacenter_id` to `ignore_changes`. Plan. Expected: no changes. **If it plans a replace, stop here:** dropping `ovf_path` is out as written, and steps 4 to 6 need an imported VM instead. Then delete the disk block and plan. If `after` holds `disk0` and `<remove, keep disk>`, the provider detaches it. Don't apply; put the block back.
4. **Both together, the VM running.** Remove `prevent_destroy` from the file resource and apply. Then delete the disk block and the file resource together, plan, and apply. Expected: the log starts with `vsphere_virtual_disk.data: Destroying...`, which fails because the file is locked, and Hard disk 2 is still on the VM. Put both back and plan: expected, no changes. If the file was deleted instead, record that, and run the runbook's clean up.
5. **`create_before_destroy`.** Add `create_before_destroy = true` to the file resource's `lifecycle` and apply, even if the plan shows no changes. Delete both together again, plan, and apply. Expected: `vsphere_virtual_machine.spike: Modifying...` finishes first, then the file is destroyed. Hard disk 2 and `volumes/spike/data.vmdk` are both gone.
6. **Two applies.** Put both back without `create_before_destroy` and apply. Delete the disk block alone and apply. Expected: Hard disk 2 is gone and the file is still there. Then delete the file resource and apply. Expected: the file is gone.
7. **By hand, as the worker would.** Put both back and apply. Unmount the volume in the guest, and remove Hard disk 2 in the host client without deleting its file. Delete the disk block and plan. Expected: no change of the VM.
8. **Clean up** as in the runbook's step 5, and record each step's order, labels and results on this issue.

## Acceptance criteria

- The hand test's results are on the issue, and the owner has picked an option.
- Deleting an attached volume takes it off the VM, then deletes its file, whether the instance was created from an image, imported or moved. Every other disk stays as it was, and no step leaves a VM listing a file that is gone.
- The reason on Disks goes. The plan check still refuses deleting a file that a VM holds at that moment.
