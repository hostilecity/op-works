# VM-ONE-SHAPE: one VM module shape for created, imported and moved VMs

Implementation details for the GitHub issue with this key. Requirements: FR-2.3, FR-2.2, FR-2.4. Decision: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), point 9 (owner, 2026-12-13): a created VM and an imported VM are treated exactly the same, and Terraform manages CPU, memory and disk growth the same way for created, imported and moved VMs. TENANT-MOVE waits for this issue, so a move writes this one shape.

No mockup: Resize's form doesn't change. A disk was never refused for an imported VM on screen; the hint "a disk can grow, never shrink" now holds for every VM.

## Why

On main (2026-12-13) there are two modules:

| | `tf-config/modules/vm` | `tf-config/modules/vm/imported` |
|---|---|---|
| Used by | `platform/spike.tf` (off), `tf-config/test-boot`, and every VM the console requests | all seven instance files: `fleet`, `sandbox`, `security`, `console`, `lb`, `shadetree`, `stg-shadetree` |
| VM resource | `vsphere_virtual_machine.this` | `vsphere_virtual_machine.vm` |
| Record | `cloudflare_record.this[0]` | `cloudflare_record.this` |
| `datacenter_id` | `var.placement.datacenter_id` | unset (R103-2: refused without `ovf_deploy`) |
| Source | `ovf_deploy` (`ovf_path`), `clone` (`template_uuid`, vCenter only, never used) | none |
| Disk | `label = "disk0"` | `label = "Hard disk 1"`, `keep_on_remove = true` |
| `ignore_changes` | `extra_config` | `extra_config`, `disk`, `scsi_controller_count`, `sata_controller_count`, `ide_controller_count` |

`disk` is ignored for the imported shape, so its `keep_on_remove = true` is never applied either (state keeps what the import recorded), and a resize that grows an imported VM's disk merges with no disk change in its plan.

What the vSphere provider does (its source, `vmware/terraform-provider-vsphere`, read 2026-12-13), which the shape below is built around:

- every field of `ovf_deploy` is `ForceNew`;
- while `ovf_deploy` is in the **configuration**, each plan checks that the local OVA exists (`os.Stat`), and the provider skips `DiskDiffOperation`. The source reading had it that `ignore_changes` hands the provider state's block even after `ovf_path` leaves the file; spike step 6 found otherwise: with `ovf_path` dropped, the plan no longer checked the OVA, and planned with it moved away and again with it back;
- `datacenter_id` without `ovf_deploy` is an error;
- `keep_on_remove` is Terraform-only, but a change to it alone still shows as an in-place update;
- an imported disk takes vSphere's own device label, `"Hard disk 1"`, whatever the configuration says (`DiskImportOperation`; `disk<N>` only when vSphere has none). So every imported or moved VM's state holds `"Hard disk 1"`, a created one's included: spike step 7 confirmed it (with `"disk0"` the import plans the disk's removal and a new one).

## Scope

### First, a spike

**Done, and passed** (2026-12-14, on the ESXi host, vsphere 2.12.0, cloudflare 4.52.8, Terraform 1.17.3; results in [#239's comment](https://github.com/hostilecity/op-works/issues/239#issuecomment-7704090461), the kit in #245):

- **Step 2:** converting both is moves only. The imported VM's plan is its two moves, 0 to add, change or destroy; the created VM's has nothing.
- **Step 3:** each disk grows in place by 2 GB (created `"disk0"` 20 to 22, imported `"Hard disk 1"` 10 to 12), with the same VM and disk UUIDs.
- **Step 4:** CPU and memory change in place on both.
- **Step 5:** a wrong label on the created VM plans a relabel in place; on the imported VM it plans **removing its disk and adding a new `"disk0"`**. The provider stops neither, so the console's disk check is the only guard. Every wrong-label and shrink plan was refused by it; the shrink plans also carried the label change, so a shrink alone wasn't isolated.
- **Step 6:** with the OVA moved away and `ovf_path` still set, the plan failed on the missing file. With `ovf_path` dropped, it planned with the OVA gone, and again with it back. Those plans were saved without a summary, so whether they were otherwise empty isn't recorded.
- **Step 7:** importing the created VM into the shape with `"disk0"` plans the disk's removal (refused); with `"Hard disk 1"` the VM has no change. The record's import plans an in-place update of `content` and `allow_overwrite` with the same value (the import doesn't read them back).
- Not covered: the imported VM's guest filesystem grow (no login on it).

The kit (`tf-config/test-shapes/`) was removed by VM-ONE-SHAPE's pull request: its `today/` root called `modules/vm/imported`, which is gone, and its `module/` is now `modules/vm`. It stays in git history at #245's merge, and its runbook (`docs/runbooks/vm-one-shape-spike.md`) says so.

The plan as it was:

Before any console code, in `tf-config/test-shapes/`, with local state as `tf-config/test-boot` has (two throwaway VMs, records in hostilecity.net named `shape-new-vm` and `shape-old-vm`, all destroyed at the end):

1. **Set up with today's modules.** `shape-new` is created from the current OVA through today's `modules/vm` (cloud-init, `dns_record = true`). `shape-old` is created by hand in the ESXi host client, then imported through today's `modules/vm/imported` with `import` blocks, as #102 did. Record `terraform show -json` for both: each disk's `label`, `size`, `keep_on_remove`, and whether `ovf_deploy` and `datacenter_id` are in state.
2. **No-change conversion of each.** Switch both to the new `modules/vm` (below), with `disk_label = "disk0"` and `"Hard disk 1"`. `shape-old`'s plan shows only the two moves, 0 to add, change or destroy. `shape-new`'s shows nothing. `terraform apply` of each records the moves.
3. **A disk grow on each.** Raise `disk_gb` by 2. Each plan is one in-place update of `vsphere_virtual_machine.this`, changing only `disk[0].size`. Apply. vSphere shows the bigger disk, the vSphere UUID is the same, and nothing was replaced. `shape-new`'s guest grows its root filesystem by itself; `shape-old`'s is grown with the README's disk-resize runbook.
4. **CPU and memory on each.** An in-place update with the provider's power-off, as Resize does today.
5. **A wrong label.** `disk_label = "disk0"` on `shape-old`: record the plan (expected: the disk deleted and a new one added). The console's disk check must refuse that JSON.
6. **The OVA after creation.** With `shape-new`'s OVA renamed, record whether its plan fails. Then drop `ovf_path` from its file, with `ovf_deploy` and `datacenter_id` ignored, and record the plan and whether the OVA check still runs. This informs a later decision on freeing an OVA; it doesn't block this issue.
7. **Import into the shape.** Forget `shape-new` with a `removed` block and import it into a second test root written in this shape without `ovf_path`, at `vsphere_virtual_machine.this` and `cloudflare_record.this[0]`. Expected from the provider's source: with `disk_label = "disk0"` the plan relabels the disk (refused, not applied), and with `"Hard disk 1"` it imports cleanly; the next plan shows no changes, and state has `"Hard disk 1"` and no `ovf_deploy`. TENANT-MOVE's spike builds on this.

Steps 2 and 3, for both VMs, must pass. If either fails, stop: the issue goes back to the owner, and TENANT-MOVE stays blocked. Record every plan in the issue.

### The module

`tf-config/modules/vm` becomes the only VM module:

```hcl
resource "vsphere_virtual_machine" "this" {
  name             = var.name
  datacenter_id    = var.ovf_path == null ? null : var.placement.datacenter_id
  resource_pool_id = var.placement.resource_pool_id
  datastore_id     = var.placement.datastore_id
  host_system_id   = var.placement.host_system_id
  num_cpus         = var.num_cpus
  memory           = var.memory
  guest_id         = var.guest_id

  network_interface {
    network_id = var.network_id
  }

  dynamic "ovf_deploy" {
    for_each = var.ovf_path == null ? [] : [var.ovf_path]
    content {
      local_ovf_path    = ovf_deploy.value
      disk_provisioning = "thin"
    }
  }

  disk {
    label          = var.disk_label
    size           = var.disk_gb
    io_share_count = 1000
  }

  extra_config = ...as today...

  lifecycle {
    ignore_changes = [extra_config, ovf_deploy, datacenter_id, scsi_controller_count, sata_controller_count, ide_controller_count, nvme_controller_count]
  }
}

moved {
  from = vsphere_virtual_machine.vm
  to   = vsphere_virtual_machine.this
}
```

- **`disk_label`:** a required variable with no default, validated as `"disk0"` or `"Hard disk 1"`. Every caller passes it.
- **`ovf_deploy` is used only at creation.** `ignore_changes` keeps any later edit of `ovf_path` or `datacenter_id` from replacing or touching the VM. **A created VM's file keeps its `ovf_path`** (decided in VM-ONE-SHAPE, after spike step 6). The provider checks the OVA on every plan while the block is in that VM's configuration, so the OVA stays on the worker while the VM exists, and `Image`'s retirement refusal for an OVA a file names stays as it is. Step 6 showed that dropping `ovf_path` stops that check, so the OVA *could* be freed; but whether that plan is otherwise empty wasn't recorded, and the console reads a VM's image (`instances.ovf_path`, its family and retirement) from it. Freeing a created VM's OVA is left to a later item, which first records a no-change plan without `ovf_path` on the homelab. A move frees it already (below).
- **`clone`, `template_uuid` and the precondition go.** Without vCenter they never worked here, and an imported VM has neither source.
- **`thin_provisioned` goes** (it was null without `clone`). **`keep_on_remove` stays unset:** false, as both shapes' states hold (spike step 1 confirms). The disk check below guards a wrong label instead.
- **The record,** with VM-DNS-ZONE's data source, keeps `count = var.dns_record ? 1 : 0` and the existing `moved` from `cloudflare_record.this` to `this[0]`.
- **Both `moved` blocks stay** after the conversion: one whose `from` isn't in state does nothing.
- **`modules/vm/imported` is deleted**, with its header's reasoning moved into `modules/vm`'s header.

### Converting every instance file, with a no-change plan

One pull request. A rake task, `bin/rails vms:convert_one_shape`, renders each current instance file with the console's generator and its last values, plus `disk_label` read from the root's last plan's state (`disk[0].label`). It refuses a label outside the two, or a VM with more than one disk.

| Root | File | Change |
|---|---|---|
| `projects/fleet` | `instance_fleet.tf`, `instance_sandbox.tf` | `source = "../../modules/vm"`, `disk_label = "Hard disk 1"` |
| `projects/homealert` | `instance_security.tf` | same |
| `projects/platform` | `instance_console.tf`, `instance_lb.tf` | same |
| `projects/shadetree` | `instance_shadetree.tf`, `instance_stg-shadetree.tf` | same |
| any root | a file of a VM the console created (`modules/vm` with `ovf_path`) | `disk_label = "disk0"`; `ovf_path`, `guestinfo`, the cloud-init module and the token variable kept |
| `projects/platform` | `spike.tf` (hand-written) | `disk_label = "disk0"`, by hand |
| `test-boot` | `main.tf` (hand-written) | `disk_label = "disk0"`, by hand |

`vms:convert_one_shape` also refuses while a change of an instance file (request, resize, retire or move) is open, a file that isn't exactly the console's from its last values, and values without a DNS zone (VM-DNS-ZONE first). Every file, whatever its values say (labelled already or not), is checked against live state as the root's last plan found it: exactly one disk (not known: plan its root first), labelled as the file will be (`"disk0"` with `image_ovf`, `"Hard disk 1"` without, unless the values name one), and as big as the file's `disk_gb`. `modules/vm/imported` ignored the disk, so a file's `disk_gb` may never have matched the real disk: the one shape manages it, and a smaller file would plan a shrink that the provider refuses on every plan of that root, a larger one a grow nobody approved. These checks catch only what the console already knows; **the owner's hand plan of each root (step 1 below) is the real check** of the labels, the disk count and the sizes. Then it backfills every recorded change's and every instance's values that have no `disk_label` with that same rule, so old changes render the converted form and Resize can use them at once. It's idempotent: run it again after the merge to backfill what was recorded since. On the pull request, every file of the seven is written by it; only `source`, the new `disk_label` line and the checksum change.

Before it merges, the worker plans each VM root on the pull request's head. Each plan must show only these moves, and 0 to add, change or destroy:

- `module.<vm>.vsphere_virtual_machine.vm` has moved to `module.<vm>.vsphere_virtual_machine.this`;
- `module.<vm>.cloudflare_record.this` has moved to `module.<vm>.cloudflare_record.this[0]`.

`Runs::TerraformPlan#changes` already drops `no-op` actions, which is how a moved resource appears, so the console reads each as "No changes". A created VM's file plans nothing at all.

The owner's steps. The hand applies run outside the console's disk check, so each applies only a saved plan that was read first:

1. **Before the merge, plan each VM root by hand** on the pull request's head (`tf-config/bin/tf <root> init`, then `tf-config/bin/tf <root> plan -out=convert.tfplan`). It must say "0 to add, 0 to change, 0 to destroy" with exactly the expected moves. **Any `~ disk` change, or a shrink error from the provider, means stop:** set that VM's `disk_gb` to state's size first. This plan is the real check of every VM's label, disk count and size.
2. **Merge**, and don't start any console change (request, resize, retire, move) between the merge and the console's deploy.
3. **Apply each VM root once** from a fresh saved plan: `tf-config/bin/tf <root> plan -out=convert.tfplan`, confirm "0 to add, 0 to change, 0 to destroy" and the moves again, then `tf-config/bin/tf <root> apply convert.tfplan`. That records the moves in state; it changes nothing in vSphere or Cloudflare. Until then plans keep showing the moves, and TENANT-MOVE refuses a VM whose state still has the old addresses. A console Refresh between the deploy and these applies shows "No changes" (moves aren't counted), and a Resize in that window applies the moves with its grow, under the disk check: both are safe.
4. **Refresh** in the console, then run `bin/rails vms:convert_one_shape` to backfill old change rows.

### The console

- **`Generated::InstanceFile`:**
  - `source = "../../modules/vm"` for every file;
  - a required `disk_label:` keyword, in `DISK_LABELS = ["disk0", "Hard disk 1"]`, written for every file and carried in the values hash (`"disk_label"`);
  - `ovf_path`, `guestinfo`, the cloud-init module and the token variable still only when `image_ovf` is given (`requested?`).
- **`Runs::TerraformPlan`:**
  - `VM_MODULE` matches `modules/vm` only;
  - `declared` reads the `disk_label` literal;
  - each instance gains `disk_label` from state (`disk[0].label`), stored on `instances.disk_label`, and how many disks state holds, on `instances.disk_count` (the conversion refuses a VM with more than one);
  - **a disk check** for every change's plan (`ChangeRequestWork`): an update of a `vsphere_virtual_machine` whose `disk` list differs in anything but a larger `size` on a disk with the same label is refused, with what differs: "The plan would change sandbox's disks beyond growing Hard disk 1 (1 disk before, 2 after): refused." It covers every root of a combined plan. A setting only known after the apply (a new disk's UUID) is the provider's and isn't compared. A replace of any VM (`delete` and `create`, either order) is refused too, whatever the change, since it deletes the disks: "The plan would replace sandbox, deleting its disks: refused." A delete alone is a retire's, checked against its kind as before. A new size not known before the apply has its own words.
- **`VmRequest`** writes `"disk_label" => "disk0"`.
- **Old values** (a change recorded before this issue, without `disk_label`): `InstanceFile` renders them as they were (`modules/vm/imported` without `image_ovf`, no `disk_label` line), as VM-DNS-ZONE does for values without a zone, but `writable?` is false and `Generated::Writer` refuses them (`:no_disk_label`, "Run bin/rails vms:convert_one_shape, or request it again."). The in-place move (`MoveRequest`, until TENANT-MOVE replaces it) refuses them like Resize: "Its disk label isn't known yet: refresh, then move <vm>."
- **`ResizeRequest`:**
  - disk growth for every VM, with no shape-based refusal (the refusal TENANT-MOVE planned isn't built);
  - values without `disk_label` (a change merged before this issue and not planned since) are refused with "Its disk label isn't known yet: refresh, then resize.";
  - `grows_in_guest?` reads a new `instances.guest_grows_disk`. `Runs::ApplyJob` sets it on the instance when the creating request is applied, from `change.guest_grows_disk` as today, and the migration copies it from each instance's creating request. A new name's row doesn't exist at that apply, so `Runs::InstanceSync` copies it from the creating request when it first sees a VM (or sees one again under a retired one's name). TENANT-MOVE's step 5 moves it with the row. An imported VM is false, so the form keeps pointing to the README's disk-resize runbook for the filesystem.
- **`MoveRequest`** (TENANT-MOVE) writes this shape from the VM's last values: no `ovf_path` and no cloud-init module, and `disk_label = "Hard disk 1"` for every moved VM, since the import labels the disk as vSphere does, a created VM's `"disk0"` included (spike step 7 confirmed it).
- **`Runs::Drift`:** `IGNORED_OUTSIDE` adds `ovf_deploy`, `datacenter_id` and the four controller counts (`scsi`, `sata`, `ide`, `nvme`).
- **Docs:** ADR 0004's module section, `modules/vm`'s header, and the README's Terraform section.

## Edge cases

- **A VM with two disks** (none on main): the rake task refuses it. It's converted by hand in a pull request whose plan shows only moves.
- **A change open on an instance file when this lands** (a request, resize or retire): its pull request has the old form. The rake task refuses while any is open: finish or close it first.
- **The image test boot** (`tf-config/test-boot`) has local state and is never converted: each run makes a new VM, with `disk_label = "disk0"`.
- **An OVA a created VM still names** can't be retired, as today. A move frees it, since the moved file has no `ovf_path`.

## Test notes

- `terraform test` in `modules/vm`, with mocked providers: `disk_label` validation, `datacenter_id` null without `ovf_path`, and the record's `count`.
- `InstanceFile` specs: `disk_label` is required and written for both kinds of file, with stable checksums; the seven files on main render with only `source` and `disk_label` changed (plus VM-DNS-ZONE's `dns_zone`).
- Disk-check specs over plans shaped as the spike recorded them (rebuilt from the `inspect.sh` summaries in #239's comment, since the raw plan JSON stays on the owner's laptop): a size grow passes; a relabel, a delete, an added disk and a shrink are refused, each with its words.
- `ResizeRequest` specs: an imported VM's disk grows; values without `disk_label` are refused; `grows_in_guest?` reads the instance column.
- On the homelab: the conversion pull request's four no-change plans, then a 2 GB disk grow of `sandbox` through Resize, recorded in the issue.
