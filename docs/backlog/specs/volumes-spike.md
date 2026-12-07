# VOLUMES-SPIKE: prove a standalone virtual disk survives replacing its VM on ESXi

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md), OQ-10.

## Scope

- A throwaway root in `tf-config/test-volumes/` (no backend: local state, destroyed after) against the homelab ESXi host:
  - `vsphere_virtual_disk` at `[datastore1] volumes/spike/data.vmdk`, datacenter `ha-datacenter`, `prevent_destroy`.
  - A VM from the current image's OVA through `modules/vm`, with the disk attached (`attach = true`, unit 1).
- Steps, each with its plan output kept for the issue:
  1. Apply; write a file to the disk from the VM.
  2. Replace the VM (a changed `terraform_data` the VM's `replace_triggered_by` watches, and a newer OVA); confirm the plan replaces only the VM and the file is back.
  3. Grow the disk; confirm the guest sees it without a reboot.
  4. Destroy the VM alone; confirm the `.vmdk` stays on the datastore.
- Also check: `disk.EnableUUID` so `/dev/disk/by-id` is stable, and whether the OVF deploy tolerates a second `disk` block.
- Record the answers in ADR 0017 and close OQ-10. If the provider can't do it on standalone ESXi, write down the fallback (for example, a govc step the worker runs) before VOLUME-DISKS starts.
