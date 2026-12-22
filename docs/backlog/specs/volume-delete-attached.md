# VOLUME-DELETE-ATTACHED: delete a volume attached to an instance created from an image

Implementation details for the GitHub issue with this key. Requirements: FR-7.1. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md). Builds on [VOLUME-DISKS](volume-disks.md) part 3.

**The way to do it is the owner's choice and isn't made yet.** Run the hand test below first: it says which options work.

## Today

Delete works for a volume attached to nothing and, by the provider's source, for one attached to an imported or moved instance. For an instance the console created from an image it is refused: Disks says "Can't delete yet: attached to db-1" in place of the button, the server refuses the form, and the plan check refuses the plan before anything is unmounted or merged.

## Why

Read from the source of hashicorp/vsphere 2.12.0, the version every root locks. Not yet seen in a real plan.

- A created instance's file keeps `ovf_path`, so its VM has `ovf_deploy`. The provider then skips `DiskDiffOperation` (`vsphere/resource_vsphere_virtual_machine.go`, line 1025). That is the code that labels a disk to be detached `<remove, keep disk>` (`vsphere/internal/virtualdevice/virtual_machine_disk_subresource.go`, line 707).
- The apply detaches only disks with that label or `<deleted>` (the same file, `diskApplyOperationDelete`, line 307). Without it the disk is only missing from the plan's list, and the VM keeps it.
- The same apply then deletes the volume's file. On a running VM, ESXi should refuse, as it did a grow of a file in use (#142). On a VM that is off, the file may go while the VM still lists it, and the VM may not start again.
- Terraform matches the disks by position, so when another volume comes after the deleted one, the plan gives it the deleted one's uuid and key.

## Options

| Option | How | What it needs |
|---|---|---|
| **Drop `ovf_path` from the file first** | A change before the Delete writes the instance's file without `ovf_path`. The provider then sees no `ovf_deploy` and labels the disk itself. | A real plan showing that dropping it changes nothing and that the provider then labels the disk. #239's step 6 planned with the image gone once `ovf_path` was dropped, which suggests so, but Terraform's `ignore_changes` may still pass `ovf_deploy` on from state. Rebuild needs an image in the file today, so it would have to read it from somewhere else. No new permission. By the source, no restart. |
| **The worker detaches the disk through vSphere** | After the unmount, the worker removes the disk from the VM (`ReconfigVM_Task`, remove, keeping the file). Terraform then only deletes the file. | Virtual machine › Change Configuration › Remove disk, checked by the vSphere integration's Test. A hot remove, so no restart expected. The plan changes once the disk is off, so what the approval binds to has to be worked out, and so does putting the disk back when a later step fails. |
| **Delete only when the instance is rebuilt or retired without it** | Retire already leaves its volumes unattached, and an unattached one can be deleted today. Rebuild would gain a way to leave a volume off the new VM. | No new permission. A rebuild means downtime and a new system disk. Its plan check, which refuses a volume left off, would have to allow the chosen one. |

## Hand test

About 30 minutes, on the throwaway VM of [the volumes spike](../../runbooks/volumes-spike.md) (`tf-config/test-volumes`, local state). Never on a real instance. Commit none of the edits, and post no `.tfplan`, state or raw plan JSON: they hold the vSphere password.

1. **Set up.** Follow the runbook's Setup and step 1. In ESXi's host client, the VM lists Hard disk 2. Set `enable_disk_uuid = true` on the VM and apply, so later plans don't carry the runbook's `enable_disk_uuid` change.
2. **Does the provider skip the detach?** In `main.tf`, delete the VM's second `disk` block. Keep `vsphere_virtual_disk.data`, so its file is never at risk. Run `terraform plan -out=a.tfplan`, then:
   ```
   terraform show -json a.tfplan | jq '.resource_changes[] | select(.type=="vsphere_virtual_machine") | {actions: .change.actions, before: [.change.before.disk[].label], after: [.change.after.disk[].label]}'
   ```
   Expected: `after` holds only `disk0`. Apply it. Expected: the host client still lists Hard disk 2. Put the block back and plan again. If it doesn't show "No changes", record what it shows, then destroy the VM alone and apply again before step 3.
3. **Option 1.** In the VM, delete the `ovf_deploy` block and the `datacenter_id` line, and add `ovf_deploy` and `datacenter_id` to `ignore_changes`. Plan. Expected: no changes. **If it plans a replace, stop: option 1 is out as written.** Then delete the second `disk` block again and run step 2's commands with `b.tfplan`. If `after` holds `disk0` and `<remove, keep disk>`, option 1 works: apply, and check that Hard disk 2 is gone from the VM and `volumes/spike/data.vmdk` is still on the datastore. If `after` holds only `disk0`, it doesn't.
4. **Option 2.** Restore `main.tf` as step 1 left it and apply, so the disk is attached again. With the VM running and the volume unmounted, remove Hard disk 2 in the host client without deleting its file. Delete the second `disk` block and plan. Expected: no change of the VM, and the file still on the datastore.
5. **Clean up** as in the runbook's step 5, and record each step's labels and results on this issue.

## Acceptance criteria

- The hand test's results are on the issue, and the owner has picked an option.
- Deleting a volume attached to an instance created from an image takes it off the VM, then deletes its file. Every other disk stays as it was, and no step leaves a VM listing a file that is gone.
- The reason on Disks goes. The plan check still refuses a volume that is only missing from the plan's list.
