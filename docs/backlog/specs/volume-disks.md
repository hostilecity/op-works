# VOLUME-DISKS: volumes in the vm module, instance files and the Storage tab

Implementation details for the GitHub issue with this key. Requirements: FR-7.1, FR-7.4, AC-7.3. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Scope

- **vm module.** A `volumes` input (name, size in GB); each becomes a `vsphere_virtual_disk` at `volumes/<instance>/<name>.vmdk` with `prevent_destroy`, and an attached `disk` (unit 1 onward, in name order so units don't move). `disk.EnableUUID = "TRUE"`.
- **cloud-init.** For each volume: if the device has no filesystem, `mkfs.ext4 -L opw-<name>`; then an fstab line by `LABEL=opw-<name>` at `/srv/<name>` with `nofail`, and grow the filesystem to the disk. Never formats a disk that has a filesystem.
- **Generated instance file.** Volumes are declared there; `VmRequest`, resize and a new `VolumeChange` write them. Names: lowercase letters, digits and hyphens, unique per instance. Sizes only grow.
- **Delete.** A change request that types the volume's name and takes a fresh second factor; it removes the disk and the `prevent_destroy` in one generated change.
- **Retire.** Removes the VM and keeps the disks: they move to `tf-config/projects/<project>/volumes_<name>.tf` (generated), listed under Instances as detached. A request with the same name takes them back.
- **Storage tab.** Per VOLUMES-MOCKUPS.
