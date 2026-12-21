# VOLUME-REBUILD: rebuild an instance on the current image, volumes kept

Implementation details for the GitHub issue with this key. Requirements: FR-7.2, AC-7.1, AC-7.2. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Status

- **Built** (PR for #146, part one):
  - **Marker:** `modules/vm` takes `rebuild`, a change's id or null, watched by `terraform_data.rebuild`, and the VM has `replace_triggered_by` on it. Creating the marker, as the first plan after this does for every VM, triggers nothing: only its update replaces the VM. The console takes that first creation for no change of the instance (`TerraformPlan.unset_marker?`) and shows no drift for it. `InstanceFile` writes `rebuild = "<id>"` only for a VM created from an image, and every later file keeps it, as the plan reads it back (`declared`).
  - **Change:** a `rebuild` kind writes the instance's file with its family's promoted image and the marker set to the change's own id, taken from the sequence before the change is saved (`RebuildRequest`). It is refused for an instance not created, protected, hand-written, imported or moved (no `ovf_path`), with disks its file doesn't declare, with a change of its file or services open, or under a move's hold.
  - **Plan check:** a rebuild may replace its own VM only, and only when the new VM keeps the system disk's label at a size no smaller and attaches every volume again from the same file at the same unit and label, none left off or added (`TerraformPlan#rebuild_refusal`). Every other VM's replace is refused as before, and so is any `vsphere_virtual_disk` delete or replace, whatever the change. Besides the marker's update, the VM's replace and its record's update, anything in the plan is refused with Plan again (`refuse_rebuild_plan!`).
  - **After the apply:** with volumes, the `volumes` step runs first, with the change as a parameter. Once it succeeds, it installs the services again from main (`service_install`, as main's file and the ansible/ tree were at the apply). Without volumes, the install starts at once. A failure leaves Retry on the run. The new VM's `guest_grows_disk` is recorded from main's template, as a request's is.
- **Pending owner answers, not built:** the backup run before the change and how it gates opening it, the skip with a second factor, the Settings tab's Rebuild card, the guest shutdown before the apply, forgetting the old SSH host key, and the fleet agent's host. Also refused, pending confirmation: a service whose data path is on the system disk (it would be lost).

## Scope

- **Marker.** The instance file has `rebuild = "<change id>"` watched by a `terraform_data`, and the VM has `replace_triggered_by` on it. A rebuild sets the marker and the current image in one generated change, so the plan replaces the VM only. A plan that would destroy a volume is refused.
- **Backup first.** If the instance has a backup policy, a `backup` run for it starts first and the change request opens only when it succeeds. Skipping takes a fresh second factor and is audited.
- **After the apply.** First boot mounts the volumes by label and enrolls the fleet agent; the worker then runs the instance's services (`service_apply`), and the run is done when they succeed.
- **Not for imported instances** (a file with no `ovf_path`: imported in #102, or moved), which have no image to rebuild from.
