# VOLUME-DISKS: volumes in the vm module, instance files and the Storage card

Implementation details for the GitHub issue with this key. Requirements: FR-7.1, FR-7.4, AC-7.3. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Scope

- **vm module.** A `volumes` input (name, size in GB); each becomes a `vsphere_virtual_disk` at `volumes/<instance>/<name>.vmdk` with `prevent_destroy`, and an attached `disk` (unit 1 onward, in name order so units don't move). `disk.EnableUUID = "TRUE"`.
- **cloud-init.** For each volume: if the device has no filesystem, `mkfs.ext4 -L opw-<name>`; then an fstab line by `LABEL=opw-<name>` at `/srv/<name>` with `nofail`, and grow the filesystem to the disk. Never formats a disk that has a filesystem.
- **Generated instance file.** Volumes are declared there; `VmRequest`, resize and a new `VolumeChange` write them. Names: lowercase letters, digits and hyphens, unique per instance. Sizes only grow.
- **Delete.** A change request that types the volume's name and takes a fresh second factor; it removes the disk and the `prevent_destroy` in one generated change.
- **Retire.** Removes the VM and keeps the disks: they move to `tf-config/projects/<project>/volumes_<name>.tf` (generated), listed under Instances as detached. A request with the same name takes them back.
- **Storage card.** On the Settings tab, per VOLUMES-MOCKUPS (below).

## Additions (ADR 0017 amendment; owner, 2026-12-19)

Mockups: [`storage.html`](../../mockups/console/storage.html), [`storage-dialogs.html`](../../mockups/console/storage-dialogs.html), [`storage-states.html`](../../mockups/console/storage-states.html), [`request-volumes.html`](../../mockups/console/request-volumes.html).

- **Where volumes are added:** the instance's Settings tab and Request instance.
- **The Storage card** sits on the Settings tab beside Size. One row for the system disk and one per volume: name and size, mount point (`/` or `/srv/<name>`), used % and fill date, and the services with paths on it. The system disk grows with Size, so its row links there. Add volume asks a name and a size only; the mount point follows from the name. Grow takes a larger size only. Delete is per ADR 0017 (its own change, the name typed and a fresh second factor), and is **refused while any service in main's services file has a path on the volume**, the button disabled and naming why. While a change is open, its volume shows Adding, Growing or Deleting with a link to the pull request. The Rebuild and retire content moves onto the same tab, unchanged.
- **Sizes move onto the Storage card.** The Sizes card (`_sizes.html.erb`) comes off the Services tab. Its filesystem rows give the card's use and fill dates, matched by mount point; before the first sample a row says "Not measured yet". Download CSV moves to the card's header. The database rows stay on the PostgreSQL tab, which doesn't change. The rail's Disk signal (`disk_signal`), with the instance list's disk chip that uses it, links to the card (`tab: "settings"`, `anchor: "storage_heading"`) in every state, and the disk-fill alert (`Alerts::CheckJob#check_sizes`) ends "See <instance>'s Storage card on its Settings tab."
- **Request instance** gets an optional Volumes step after size and image: rows of name and size, each showing its `/srv/<name>`, checked as Add volume is. The Services step's path dropdowns list them (VOLUME-ROLES).
- **The plan check** (`Runs::TerraformPlan#disk_refusals`) refuses, for every volume: a smaller size, a changed label or unit, and a deletion of the disk or its `vsphere_virtual_disk`, unless the change is that volume's Delete.

## Open questions

1. **A volume added to a running instance.** cloud-init formats and mounts volumes at first boot only, so a volume added later needs another step to format it (blank only) and mount it by label after the apply. The earlier draft of this PR proposed an Ansible step that runs before the services, finding each disk by its SCSI unit.
2. **Units in name order.** A new volume whose name sorts before an existing one would move that one's unit. Proposed: each volume gets the next free unit (1 to 6, then 8 to 15), written in the instance file and never changed.
3. **Unmounting before Delete.** Proposed: before the apply of a Delete, the worker unmounts the volume and drops its fstab line, and stops the apply if the unmount fails.
4. **`disk.EnableUUID` on existing instances.** Turning it on for a running instance needs a power cycle. Should it be set for new instances only, or powered off with Resize's confirmation on the first volume change?
5. **Other filesystems.** The size check also reads filesystems that are neither the system disk nor a volume (such as `/boot/efi`). The card leaves them out, as drawn, and the CSV keeps them.
6. **Taking back detached volumes in Request instance.** ADR 0017 lets a new instance with the same name take back its detached volumes. How the Volumes step offers them isn't drawn.
