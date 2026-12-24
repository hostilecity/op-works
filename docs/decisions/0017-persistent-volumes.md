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
- **Back up first.** If the instance has a database backup policy (ADR 0018), the rebuild first takes a backup and waits for it to succeed; a failure stops the rebuild. Skipping the backup takes a fresh second factor and is in the audit log (owner, 2026-12-06). Volumes themselves aren't backed up as files: what matters on them is the database. (Amended by [ADR 0006](0006-operator-authentication.md), 2026-12-22: see FR-S.2 for when a new code is needed.)
- **Never shrunk or deleted implicitly.** Volumes only grow. Deleting one is its own change request: the operator types its name and gives a second factor, and the generated file drops `prevent_destroy` for that apply only.

Rejected:
- **Volumes as VM snapshots or a second datastore:** neither survives replacing the VM.
- **NFS or iSCSI from a storage VM:** another service to run and back up, and Postgres on NFS is a known way to lose data.
- **Free-standing volumes moved between VMs:** more screens and more ways to attach the wrong data (owner, 2026-12-06).

## Consequences

- An image update can be a rebuild instead of a patch: the VM is exactly the current image plus its volumes and services.
- A volume holds data that only its database backup covers; anything else on a volume is kept across rebuilds but not backed up.
- Instances from before the console keep their data on the root disk until a runbook moves it onto a volume.

## Amendment: shared volumes, placement at install, one Disks screen, explicit attach (VOLUMES-MOCKUPS, 2026-12-19; owner, 2026-12-19)

Added on top of the decision above, which stands except where the last point says otherwise. Volumes are still their own disk files, kept across rebuild and retire. They only grow, mount at `/srv/<name>` by label, and are deleted only by their own change, with the name typed and a second factor.

- **A volume can be shared.** Several services' paths can be on one volume, each in its own folder under its mount, for example `/srv/data/postgresql/17` beside `/srv/data/docker` (owner, 2026-12-19).
- **Paths are placed only at install.** A catalog role's data paths are placed when the service is installed: on a volume, or on the system disk by default. Neither install nor edit moves anything already on an instance. Moving one mount point to another disk is MOUNT-MOVE, in the backlog; until it is built, placement at install is the only placement (owner, 2026-12-19).
- **All disk management is on one Disks screen** in the main navigation. It lists every instance's system disk and every volume, attached or not. Growing a system disk, adding, growing, deleting and attaching a volume all happen there, and Resize keeps vCPU and memory only (owner, 2026-12-19).
- **Request instance keeps its Volumes step.** It can create new volumes, or attach an existing unattached volume explicitly (owner, 2026-12-19).
- **Delete is refused while a service has a path on the volume** (owner, 2026-12-19).
- **Removing a service whose data is placed on a volume is refused** (owner, 2026-12-21). Its placement is what keeps the volume's Delete refused; removing it would let the volume be deleted under the data, or an install again start an empty database elsewhere. A service on the system disk is removed as before.
- **Volumes are attached only explicitly.** A volume goes on an instance only through an explicit Attach, either on the Disks screen or in Request instance's Volumes step. **Any instance** can attach an unattached volume. This replaces two parts of the "Owned by one instance" point above: that a new instance requested with the same name can take a retired instance's volumes back, and that a volume is attached only to the instance named in its path. Retiring an instance still detaches and keeps its volumes, which show as unattached on the Disks screen (owner, 2026-12-19).
- **`disk.EnableUUID` is set on every instance.** On an existing instance, the first volume change turns it on. That powers the instance off, which the plan shows and approval asks to confirm (owner, 2026-12-19).

## Amendment: growing an attached volume powers its instance off (VOLUME-DISKS; owner, 2026-12-20)

- **The spike answered OQ-10: yes** (VOLUMES-SPIKE, #142). On this standalone ESXi host the provider creates a volume's file and attaches it beside the OVF disk in one apply, keeps it at the same unit through a VM replace, keeps the file when the VM is destroyed, and deletes it only without `prevent_destroy`. It can't grow the file of a running VM's disk: ESXi locks it, and ESXi's own Edit settings fails the same way.
- **Growing an attached volume powers its instance off for the grow** (owner, 2026-12-20). The plan shows the power-off and approval asks to confirm it, as for a CPU resize. The instance starts again straight after, and the filesystem grows online. An unattached volume grows with no downtime.
- **Attach stays within the volume's tenant** (owner, 2026-12-20): "any instance" in the amendment above means any instance in the same tenant, whose Terraform root holds the volume. A volume never moves between roots.
- **A volume's name is 1 to 12 characters** (owner, 2026-12-20), so its filesystem label `opw-<name>` fits ext4's 16 characters.
- **The vSphere integration's account must have Datastore › Browse datastore** (owner, 2026-12-20): the worker reads an unattached volume's real size with it, since Terraform's state can't be trusted for it. The integration's Test checks for the privilege and names it when it is missing.
- **The vSphere integration's account also has Virtual machine › Interaction › Power off and Power on** (owner, 2026-12-20), so the worker itself shuts an instance's guest down for an attached volume's Grow and powers it on again. The integration's Test checks for both and names whichever is missing.
- **Added 2026-12-23, not yet confirmed by the owner: the account also needs Datastore › Low level file operations** (`Datastore.FileManagement`). The worker makes a new volume's folder with it, since the provider fails when the folder is there already (`docs/backlog/specs/volume-disks.md`). Terraform's creation of the volume's disk file needs it too, so an account that has made a volume has it. The integration's Test checks for it and names it when it is missing.
- **A retired instance's name can be requested again only when the request attaches every volume kept under it** (owner, 2026-12-21), in any root, explicitly in Request instance's Volumes step; otherwise the name is refused while any of them is kept. The request's change deletes `volumes_<name>.tf`, so nothing of the name stays kept.
- **After a request with volumes is applied, the console also runs its `volumes` step** (owner, 2026-12-21), the same job as after an Add or an Attach, with Retry, so a first-boot mount that failed shows in the console. It waits for the instance to be reachable and for cloud-init to finish, and changes nothing when cloud-init mounted everything already.
- **A Grow on an instance that is off grows the filesystem once the instance runs** (owner, 2026-12-21): Disks shows the volume as "Filesystem not grown: <instance> was off", and the instance's Disks tab has a Grow filesystem button that starts the `volumes` run; the console also starts that run itself, once, the first time a plan sees the instance running again. The mark clears when the `volumes` run succeeds. A Grow that applied but whose instance the worker couldn't power on again is marked the same way (review of #358).

## Amendment: rebuilding an instance (VOLUME-REBUILD; owner, 2026-12-21)

The rebuild in the decision above, as built. Each point is the owner's, 2026-12-21.

- **The backup gates the change** (owner, 2026-12-21). Back up and rebuild starts the instance's backup run and holds the instance from that click: no other change of it or of its volumes opens meanwhile. When the backup succeeds, the worker opens the rebuild's change itself, after checking every refusal again. If the backup fails, or a refusal applies by then, nothing is opened and the reason is shown on the Rebuild card. Skipping the backup takes a fresh second factor and is in the audit log, as above. The hold also covers the volumes step and PostgreSQL's restore, upgrade and maintenance, until the rebuild's services are applied again (review of #359).
- **"Has a backup" means the instance's PostgreSQL backup is on**, by pg_dump or pgBackRest (owner, 2026-12-21). Otherwise there is no backup step and no skip checkbox. Backups of the volumes themselves are scoped in VOLUME-BACKUPS, which decides nothing yet.
- **Data on the system disk is a warning, not a refusal** (owner, 2026-12-21). The Rebuild card lists every installed service whose data is on the system disk and says that rebuilding loses it; the operator types the instance's name. The server checks this confirmation when the change opens and again at approval, where a service now on the system disk that the confirmation didn't cover refuses the approval.
- **A protected instance is refused** (owner, 2026-12-21), and so is the console's own, whose shutdown would stop the worker mid-apply.
- **The new SSH host key is trusted only after the replace** (owner, 2026-12-21), and only in the rebuild's own volumes run, which always follows its apply, volumes or none, as its first contact with the new VM (review of #359). That run connects to the address the VM's guest tools report over the vSphere API, checked to be in its tenant's pool (a legacy tenant's: in its network's /24), with the instance's name as the host key alias, and pins the key it is offered in a known_hosts file of its own. The worker's shared file keeps the old key meanwhile, so every other run still fails on the new one. Only once that run has finished does the new key replace the host's line in the shared file, its fingerprint logged. What remains is trust on first use at that address, in that first contact.
- **A clean shutdown before the apply** (owner, 2026-12-21), with Grow's power sequence: the worker records the power-off, shuts the guest down cleanly, then applies; Terraform's replace creates and boots the new VM. If the apply fails, the worker powers the instance on again, as for a Grow, and says loudly when it can't or when the apply destroyed the old VM without creating the new one.
- **A partial apply is finished by Plan again** (review of #359). Before the apply, the worker records the VM it replaces (its id, MAC address and disks). Once the marker is in Terraform's state, the plan no longer replaces the VM, so Plan again may only create the VM, when it is gone, checked against that record (its disks) and against the static MAC address its file sets, and update its record. A VM still the old one with the new marker applied can't be finished: a new rebuild sets a new marker.
- **A rebuild on the image the instance already runs is allowed** (owner, 2026-12-21).
- **The fleet agent keeps its fleet-cmdb host** (owner, 2026-12-21), re-enrolled by the services install after the rebuild. The owner gave the console's credential fleet-cmdb's `hosts:reenroll` for it and accepted its risk (owner, 2026-12-21; ADR 0015 as amended).
- **Console-assigned MAC addresses** (owner, 2026-12-21), replacing an earlier "the instance keeps its MAC address": ESXi takes a static MAC address only in `00:50:56:00:00:00`–`00:50:56:3F:FF:FF`, and refuses the `00:0c:29` addresses it generated for every existing instance as static ones at power-on. So:
  - **A new instance** gets a static MAC address at its request, which the console allocates from that range: each one once, across every root and tenant, for current and retired instances alike, never reused. Its instance file sets it (`modules/vm`'s `mac_address`, with `use_static_mac`), and every rebuild keeps it.
  - **An existing instance**, whose MAC address ESXi generated and whose file sets none, gets its static MAC address once, at its first rebuild. The Rebuild card says that, this one time, its address may change. Later rebuilds keep the MAC address.
  - **An instance never rebuilt** sees no plan change: only a new request and a rebuild write `mac_address`, since adding it to an existing instance's file would change its network card.
  - **The plan check** requires a rebuilt VM's MAC address to be the static one its file sets, in that range. A static MAC address outside the range is refused in any plan.
  - **Legacy instances** follow the same rules.
- **No downtime estimate** is shown (owner, 2026-12-21).

## Amendment: detaching a volume (VOLUME-DELETE-ATTACHED; owner, 2026-12-22)

The owner decided the first three points, and approved the design on 2026-12-23 ([the spec](../backlog/specs/volume-delete-attached.md) says what was put to him). Its hand test passed the same day. A volume isn't detached from the console's own instance, which could take away its own data while it works: that is our choice, not the owner's decision.

- **Detach, then Delete** (owner: "Two-step: Detach, then Delete"). Detach is a change of its own on an attached volume. It leaves the volume unattached, in the instance's volumes file, as a retired instance's is. It can then be attached again or deleted. Until now, only a retire detached a volume.
- **The worker takes the disk off** (owner: "the console detaches for you"), through the vSphere API, keeping the file. That is an exception to [ADR 0001](0001-git-is-the-source-of-truth.md), written there.
- **Safe and repeatable** (owner: "`umount` errors block cleanly before any destructive action; Delete is idempotent"). A volume that can't be unmounted, or that anything still holds, isn't detached. A Delete tried again ends well, a file already gone included.
- **Why not Terraform.** On an instance created from an image it never takes the disk off (hand test, 2026-12-22, #386). On any instance, by Terraform's source, it deletes the file before it detaches the disk; that hasn't been seen in a real apply.

## Proposed amendment: moving a service's data to another disk (MOUNT-MOVE) — awaits the owner

The owner decided three points with the mockups on 2026-12-24: approving the move covers the short stop, an instance without a backup may move and is told so, and removing the old copy takes one confirmation, with no approval and no name to type. The rest isn't decided yet. It would replace "Neither install nor edit moves anything already on an instance" for one kind of change only.

- **A placed path can move** between the system disk and the instance's volumes, in a change that does nothing else. Every other change still leaves it where it is. PostgreSQL's data directory is the first.
- **It is copied while the service runs,** then the service and what uses it stop for the last changes. Approving the change covers that stop.
- **Until the service has answered from the new place, any failure goes back to the old one.** What uses it starts only after that, and from then on it goes forward.
- **The old copy is kept** until the owner removes it, in a run of its own. Its volume counts as in use until then.
- **The backup policy runs first,** as before a rebuild. An instance without a backup may move, since the old copy stays, and the change says that it has none.
