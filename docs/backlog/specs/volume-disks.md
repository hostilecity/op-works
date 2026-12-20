# VOLUME-DISKS: volumes in the vm module, instance files and the Disks screen

Implementation details for the GitHub issue with this key. Requirements: FR-7.1, FR-7.4, AC-7.3. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Status

- **Built: the system-disk part of the Disks screen** (FR-2.3, FR-7.1). Disks is in the main navigation below Instances and lists every current instance's system disk: its size, mount point `/`, used % and fill date from the size check's `/` filesystem, or "Not measured yet", with a search, the Instance filter and Download CSV (every sample of the instances listed, other filesystems and databases included). Grow opens a resize of the disk alone, a larger size only, through Resize's change and the plan check's disk refusals as they are. Resize keeps vCPU and memory, with a link to Disks. The Sizes card is off the Services tab; the Disk signal, the instance list's disk chip, the bell and the disk-fill alert ("See <instance> on Disks.") go to Disks filtered to the instance. The PostgreSQL tab doesn't change.
- **Only the disks that can be resized and monitored count** (owner, 2026-12-19): for now the system disk's root filesystem `/`; volumes join when they exist. The Disks screen, the rail's Disk signal, the instance list's disk chip and the disk-fill alert read only those (`SizeSample::MONITORED`). Other filesystems, such as `/boot/efi`, a separate `/var` or tmpfs, are ignored there, and an open alert for one is resolved on the next check; they stay in the CSV.
- **Not built yet: the Service data column.** The catalog doesn't record where a role keeps its data until VOLUME-ROLES, so the screen leaves the column out.
- **Built: volumes in Terraform and the plan check** (part 1). The spike answered OQ-10 (#142, below). modules/vm takes `volume_units` (name to SCSI unit, literals) and `volume_paths` (name to its file, a reference to the volume's `vsphere_virtual_disk`, so the file exists before the VM attaches it), and attaches each as a `disk` labelled `volume-<name>` with `attach`, its `path`, its fixed `unit_number` and `io_share_count = 1000`, in unit order. `enable_disk_uuid` is the attribute, set by the file's `enable_disk_uuid = true` and always on with a volume. An instance file declares each volume as `resource "vsphere_virtual_disk" "<origin>_<name>"` (named for its file, `volumes/<origin>/<name>.vmdk`, so its address doesn't change wherever it is attached) with `prevent_destroy`; a plan reads the file's volumes back for Resize. Every instance requested from now on sets `enable_disk_uuid`. A volume's name is 1 to 12 characters, so `opw-<name>` fits ext4's 16-character label. `tf-config/test-instance-file/example/` is a rendered file with volumes, which Infra CI checks. The plan check and the power-off confirmation are below.
- **Built: volume rows, Add, Attach, Retire keeping volumes and the volumes step** (part 2). Each root's plan records its volumes (`Volume`, `Runs::VolumeSync`): the size git declares, the size state records and the size vSphere reports through the VM, the instance whose file attaches it, and for one declared alone the `volumes_<instance>.tf` holding it. Disks lists them below their instance, unattached ones last ("From <instance>, retired"), with use at `/srv/<name>` from the size check; All / Attached / Unattached count what the search and Instance filter leave, and an unattached volume is no instance's. A volume whose state records another size than vSphere's shows both ("State says N GB"). **Add volume** (an instance, a name and a size) and **Attach** (instances in the volume's own tenant only) each open a change (`volume_add`, `volume_attach`) that writes the instance's file again with the volume at its next free unit and `enable_disk_uuid`; an Attach also writes the volume's volumes file without it, or deletes it with its last. A name the instance has, or an Add whose `volumes/<instance>/<name>.vmdk` is already an unattached volume, is refused. While a change is open its row says Adding or Attaching, linked to it, in place of the volume it takes. **Retire** keeps an instance's volumes: the same change writes them into `volumes_<name>.tf` in its root, with any a retire of that name kept before; it is refused while another change writes that file, or when the VM has disks its file doesn't declare. After an Add or an Attach is applied, the worker runs the **`volumes` step** (`ansible/volumes.yml`, the `volumes` role and its `opw-volume` script; job type `volumes`, ADR 0003's amendment for the owner's approval), whose failed run has Retry; a requested instance's file gives cloud-init its volumes, which runs the same script at first boot. Approval's power-off confirmation now reads "for this change".
- **Remaining:** Grow and Delete of a volume (part 3, with the worker's power-off sequence and its size reads; Datastore › Browse datastore on the vSphere integration, checked by its Test, comes with the first read of an unattached volume's size there), and Request instance's Volumes step (part 4). The Disk signal, disk chip and disk-fill alert still read `/` alone. Until Grow powers the instance off, the plan check refuses a grow of a volume attached to an instance that isn't powered off.
- **To check on the host** (not yet confirmed): that `enable_disk_uuid` takes effect on a VM created from the OVF with it set, and that a plan's refresh reads an attached disk's size from vSphere (the real size the plan check uses). The spike set disk.EnableUUID through `extra_config` and didn't plan after a grow outside Terraform.

## Scope

- **vm module.** `volume_units` (name to SCSI unit) and `volume_paths` (name to its file, a reference to the volume's `vsphere_virtual_disk`); each is attached as a `disk` at its fixed unit (Units, below). The `enable_disk_uuid` attribute, not `extra_config` (spike quirk 2). Each volume's `vsphere_virtual_disk` at `volumes/<instance>/<name>.vmdk`, with `prevent_destroy`, is in the instance file.
- **cloud-init.** For each volume: if the device has no filesystem, `mkfs.ext4 -L opw-<name>`; then an fstab line by `LABEL=opw-<name>` at `/srv/<name>` with `nofail`, and grow the filesystem to the disk. Never formats a disk that has a filesystem.
- **Generated instance file.** Volumes are declared there; `VmRequest`, resize and a new `VolumeChange` write them. Names: 1 to 12 lowercase letters, digits and hyphens, unique per instance (owner, 2026-12-20: `opw-<name>` fits ext4's 16-character label). Sizes only grow.
- **Delete.** A change request that types the volume's name and takes a fresh second factor; it removes the disk and the `prevent_destroy` in one generated change.
- **Retire.** Removes the VM and keeps the disks: they move to `volumes_<name>.tf` (generated) in the instance's own root, `tf-config/projects/<project>/` or `tf-config/tenants/<tenant>/`, listed on the Disks screen as unattached. They go on an instance only through Attach, never because a new instance has the same name (owner, 2026-12-19; below).
- **Disks screen.** Per VOLUMES-MOCKUPS (below).

## Additions (ADR 0017 amendment; owner, 2026-12-19)

Mockups: [`disks.html`](../../mockups/console/disks.html), [`disks-dialogs.html`](../../mockups/console/disks-dialogs.html), [`disks-states.html`](../../mockups/console/disks-states.html), [`storage.html`](../../mockups/console/storage.html) (the Settings tab without disks), [`request-volumes.html`](../../mockups/console/request-volumes.html).

### The Disks screen

- A top-level **Disks** entry in the main navigation, below Instances. It lists every instance's system disk and every volume, attached or not. Each row shows the disk, its instance (or Unattached, with the instance it came from), size, mount point (`/` or `/srv/<name>`), used % and fill date, and the services with paths on it. Search, an Instance filter and All / Attached / Unattached narrow it. Download CSV and when it was last measured are in its header.
- **Every disk action is here**, and each opens a pull request approved like a resize:
  - **Grow a system disk**, which leaves Resize: Resize keeps vCPU and memory only. The same rules apply: grow only, and the guest grows its filesystem.
  - **Add volume:** an instance, a name and a size. The mount point is `/srv/<name>`. A name already used on that instance is refused.
  - **Grow a volume:** a larger size only.
  - **Delete a volume:** ADR 0017's own change, with the name typed and a fresh second factor. It is **refused while any service in main's services file has a path on the volume**; the button is disabled and says why.
  - **Attach an unattached volume** to **any instance** (owner, 2026-12-19). It is refused when the instance already has a volume of that name. An explicit Attach, here or in Request instance, is the only way a volume goes on an instance: a new instance with a retired instance's name doesn't take its volumes back.
- While a change is open, its disk shows Adding, Growing, Deleting or Attaching, linked to its pull request.
- **Sizes.** The Sizes card (`_sizes.html.erb`) comes off the Services tab. Its filesystem rows give the screen's use and fill dates, matched by mount point; before the first sample a row says "Not measured yet". The database rows stay on the PostgreSQL tab, which doesn't change. Filesystems that are neither a system disk nor a volume (such as `/boot/efi`) stay off the screen and are kept in the CSV (owner, 2026-12-19).
- **Links:** the rail's Disk signal (`disk_signal`), the instance list's disk chip that uses it, and the disk-fill alert (`Alerts::CheckJob#check_sizes`) link to the Disks screen filtered to that instance, in every state. The alert ends "See <instance> on Disks."
- The instance's Settings tab has no disk card. Size says where disks are, and Rebuild and Retire stay as they are.
- **Request instance keeps an optional Volumes step** after size and image (owner, 2026-12-19). It has two parts, and each row shows its `/srv/<name>`:
  - **Add volume** gives a row of name and size, checked as Add volume is on Disks.
  - **Attach unattached volume** picks an unattached volume, refused as Attach is. That is an explicit attach, so it fits the explicit-attach rule.

  The Services step's path dropdowns list the new volumes and the attached ones (VOLUME-ROLES).

### Approved implementation choices (owner, 2026-12-19)

- **A volume added to a running instance** is formatted and mounted by an Ansible step, `volumes`, after the Terraform apply and before the services. It finds each volume's device by SCSI unit, runs `mkfs.ext4 -L opw-<name>` only when the device is blank (no filesystem signature and no partitions; it never reformats), and adds an fstab line by `LABEL=opw-<name>` at `/srv/<name>` with `nofail`. After a grow, it rescans the device and grows the filesystem online. cloud-init still does the same at first boot.
- **Units:** each volume gets the next free SCSI unit (1 to 6, then 8 to 15) when it is added or attached. The unit is written in the instance file and never changed, which replaces "in name order" above.
- **Before a Delete**, the worker unmounts the volume and drops its fstab line, and stops the apply if the unmount fails.
- **`disk.EnableUUID`** is set on every instance. On an existing instance, the first volume change turns it on, which powers the instance off: the plan shows it, and approval asks for a confirmation, as for Resize's CPU change (owner, 2026-12-19).
- **The plan check** (`Runs::TerraformPlan#disk_refusals`) refuses, for every volume, a smaller size, a changed label or unit, and a deletion of the disk or its `vsphere_virtual_disk`, unless the change is that volume's Delete.

### The spike's answers (#142, OQ-10; 2026-12-20)

- **What works on standalone ESXi:** one apply creates the volume's file and attaches it beside the OVF disk; `datacenter = "dc-01"` is accepted. Replacing the VM keeps the volume at the same unit with the same `wwn-` name. Destroying the VM keeps the file. Destroy deletes it only once `prevent_destroy` is gone.
- **A grow needs the VM off.** ESXi locks an attached disk's file while the VM runs: Terraform's grow and ESXi's own Edit settings both fail with "Unable to access file … since it is locked". With the VM off, Terraform grows the file, and `resize2fs` grows ext4 online after boot. Neither Terraform nor ESXi powers the VM off or back on for it.
- **Provider quirks the build handles:** a grow that fails still writes the new size to state, and the provider never reads a disk file's size back (below); `disk.EnableUUID` only in `extra_config` makes every plan set `enable_disk_uuid` back to null, so the attribute is set; an attached disk without `io_share_count` plans a change to 0, so it is set.

### Owner answers (2026-12-20)

- **Attach is limited to the volume's own tenant:** an instance in the same Terraform root. A volume never moves between roots.
- **Volume names are 1 to 12 characters**, so `opw-<name>` fits ext4's label.
- **The vSphere integration's account must have Datastore › Browse datastore.** The worker reads an unattached volume's real size with it. The integration's Test checks for it and names it when it is missing, built in the part that first reads a size this way.
- **A retired instance's volumes file** is `volumes_<instance>.tf` in the instance's own root, whichever its path (as built, ADR 0004).

### Grow powers the instance off (owner, 2026-12-20)

- Growing an attached volume powers its instance off for the grow. The plan shows it and approval asks for the confirmation, as for a CPU resize (`TerraformPlan#power_off?`). The instance boots straight back and the filesystem grows online. An unattached volume grows with no downtime.
- **The worker runs the whole sequence** (Grow, part 2), because Terraform's plan for a grow doesn't include the VM: shut the guest down cleanly; wait until it is powered off; apply; power the instance back on, even if the apply failed; wait for it to boot, then grow the filesystem online through the `volumes` step; confirm the real size. If power-on fails, the run fails saying the instance is off.

### State never decides a volume's size

The provider records a grow's size in state even when ESXi refused it, and never reads the file's size back, so the next plan says "No changes" while the file is still its old size. So:

- **The plan check compares each grow with vSphere's size.** The VM's refresh reads each attached disk's size from vSphere, so a plan holds a volume's real size through its VM (`TerraformPlan#volumes`: recorded, real and planned sizes). A grow to a size the file already has or exceeds is refused, with both sizes; a grow above the real size is applied from it, whatever state records.
- **Grow (part 2)** reads the real size before it proposes (the plan's, or for an unattached volume the worker's read of the file through the vSphere API), offers only larger sizes, and after the apply reads it again and fails the run if the file isn't the size asked. Growing a volume whose state disagrees with vSphere (`Volume#stale?`) beyond its real size sets state right.

