# ADR 0017: Persistent volumes are virtual disks an instance owns, kept across rebuilds

- Status: Proposed (owner decisions of 2026-12-06)
- Decision issue: DEC-17 (VOLUMES-SPIKE)
- Requirements: `FR-7.1`, `FR-7.2`, `FR-7.3`, `FR-7.4`, `FR-S.2`
- Amends: [ADR 0004](0004-generated-terraform-and-vm-module.md) (the vm module takes volumes, and instance files declare them)

## Context

Every VM keeps everything on one root disk made from the image it was deployed from. Taking a new image means patching in place, because replacing the VM loses its data: Postgres's data directory, uploads, anything an app writes. The owner wants to replace a VM's image and rebuild it from scratch without touching the volumes where that data lives (owner, 2026-12-06). The homelab is one standalone ESXi host with no vCenter.

## Decision

- **A volume is a virtual disk of its own.** Each is a `vsphere_virtual_disk` at `[<datastore>] volumes/<instance>/<volume>.vmdk`, declared in the instance's generated file with `prevent_destroy`, and attached to the VM by the vm module as an extra `disk` with `attach = true`. Destroying or replacing the VM detaches it and leaves the file. Whether the provider does all this on standalone ESXi is OQ-10, answered by VOLUMES-SPIKE before anything else is built.
- **Owned by one instance.** A volume belongs to the instance named in its path and is attached only to that instance's VM. Retiring the instance detaches and keeps its volumes; a new instance requested with the same name can take them back. There's no pool of free volumes to move between VMs (owner, 2026-12-06).
- **Mounted by label at `/srv/<name>`.** cloud-init formats a volume ext4 with the label `opw-<name>` only when it has no filesystem, and mounts it by that label with `nofail`. Catalog roles that keep data (postgres first) take a volume input and put their data on it (owner, 2026-12-06).
- **Rebuild is a change request.** The instance file carries a rebuild marker that a `terraform_data` resource watches, and the VM has `replace_triggered_by` on it. A rebuild changes the marker and the image, so the pull request's plan shows the VM replaced and every volume kept, and the apply is from merged main (ADR 0001).
- **Back up first.** If the instance has a database backup policy (ADR 0018), the rebuild first takes a backup and waits for it to succeed; a failure stops the rebuild. Skipping the backup takes a fresh second factor and is in the audit log (owner, 2026-12-06). Volumes themselves aren't backed up as files: what matters on them is the database.
- **Never shrunk or deleted implicitly.** Volumes only grow. Deleting one is its own change request: the operator types its name and gives a second factor, and the generated file drops `prevent_destroy` for that apply only.

Rejected:
- **Volumes as VM snapshots or a second datastore:** neither survives replacing the VM.
- **NFS or iSCSI from a storage VM:** another service to run and back up, and Postgres on NFS is a known way to lose data.
- **Free-standing volumes moved between VMs:** more screens and more ways to attach the wrong data (owner, 2026-12-06).

## Consequences

- An image update can be a rebuild instead of a patch: the VM is exactly the current image plus its volumes and services.
- A volume holds data that only its database backup covers; anything else on a volume is kept across rebuilds but not backed up.
- Instances from before the console keep their data on the root disk until a runbook moves it onto a volume.

## Amendment: shared volumes, placement at install, where volumes are added (VOLUMES-MOCKUPS, 2026-12-19; owner, 2026-12-19)

Added on top of the decision above, which stands as it is: volumes are their own disk files kept across rebuild and retire, only grow, mount at `/srv/<name>` by label, and are deleted only by their own change with the name typed and a second factor.

- **A volume can be shared.** Several services' paths can be on one volume, each in its own folder under its mount, for example `/srv/data/postgresql/17` beside `/srv/data/docker` (owner, 2026-12-19).
- **Paths are placed only at install.** A catalog role's data paths are placed when the service is installed: on a volume, or on the system disk by default. Nothing already on an instance is moved, and there is no move between volumes (owner, 2026-12-19).
- **Where volumes are added:** the instance's Settings tab and Request instance (owner, 2026-12-19).
- **Delete is refused while a service has a path on the volume** (owner, 2026-12-19).
