# DATA-DISKS: data disks on an instance, with services' data placed on them at install

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-2.2, FR-2.3, FR-4.1, FR-5.5). Mockups: [`instance-disks.html`](../../mockups/console/instance-disks.html), [`instance-disks-dialogs.html`](../../mockups/console/instance-disks-dialogs.html), [`instance-disks-states.html`](../../mockups/console/instance-disks-states.html), [`request-disks.html`](../../mockups/console/request-disks.html), [`services-v3-install-disks.html`](../../mockups/console/services-v3-install-disks.html). Builds on [P2-RESIZE-RETIRE](../issues.yml), [P5-SIZES](../issues.yml) and [SERVICES-MARKETPLACE](services-marketplace.md).

## The owner's decisions (2026-12-19)

- An instance has its system disk plus any number of data disks. Each data disk has a name, a size in GB and a mount point.
- Services keep data at known paths. Each path can be placed on a data disk; anything not placed stays on the system disk.
- **Disks are shared.** One disk can hold several services' paths, each in its own folder, for example `/mnt/data/postgres` and `/mnt/data/nginx-logs`.
- **Placement happens only at install.** A path is placed when its service is installed. A running service's data is never moved, and there is no move flow.
- **Removing a disk deletes its VMDK**, after an explicit confirm. Removal is refused while any service has a path on the disk.
- **Disks are added in two places:** the instance's Settings tab and Request instance.
- The Sizes card comes off the Services tab: its data moves to the Disks card, and the rail's Disk signal and the disk-fill alert link there.

## Terraform: `modules/vm`

- A new variable `data_disks`, a list of `{ name, size_gb, unit }`, empty by default. Each becomes a `disk` block (a `dynamic "disk"` after the system disk's) with `label = "data-${name}"`, `size = size_gb`, `unit_number = unit` and `io_share_count = 1000`, as the system disk has. `keep_on_remove` stays unset (false): removing the block deletes the VMDK, as the owner decided.
- **Units:** SCSI unit 1 and up on the first controller, the system disk being unit 0. Unit 7 is the controller's own and is skipped, so an instance has at most 14 data disks (units 1 to 6 and 8 to 15). The console gives a new disk the lowest free unit and writes it in the instance file; a disk's unit never changes.
- **Names can't change.** The provider keys disks on their label, so a changed name would plan the old disk's deletion. The console never offers a rename.
- **Disks only grow.** Validation in the module refuses a duplicate name, a duplicate unit, unit 0 or 7, and a size under 1 GB; a name matches `^[a-z][a-z0-9-]{0,19}$`.
- **`disk.EnableUUID`:** set with the provider's `enable_disk_uuid = true` (not through `extra_config`, which the module ignores after creation).
- **The plan check** (`Runs::TerraformPlan#disk_refusals`, which already refuses anything but growing the system disk) also refuses, for every `data-*` disk: a smaller size, a changed label or unit, and a deletion, unless the change is a Remove disk for that name. A plan that replaces the VM is refused as today.
- A module test (`tf-config/modules/vm/tests`) covers no data disks, two data disks with their labels and units, and each refused value.

## Ansible: the `data_disks` step

A role, `data_disks`, in a play before every service in `playbook.yml`, for the hosts that have data disks. The worker runs it at the start of every services apply and after a disk change's Terraform apply. For each disk:

1. **Find it by SCSI unit:** the block device whose HCTL (`lsblk -dno NAME,HCTL`) is `<host>:0:<unit>:0` on the system disk's SCSI host. Not found: the run fails naming the disk, before anything changes.
2. **ext4 only on a blank disk.** The role formats the whole device (no partition table) with `mkfs.ext4` only when `blkid -p` finds no signature and `lsblk` shows no partitions. It never reformats: a device with any filesystem or partition table is left as it is, and one that isn't ext4 fails the run naming the disk.
3. **Mount by UUID:** the mount point is created (root, 0755) and `/etc/fstab` gets `UUID=<uuid> <mount point> ext4 defaults,nofail 0 2`, then it is mounted. `nofail` lets the instance boot if the disk is missing.
4. **Grow online after a resize:** the role rescans the device (`/sys/class/block/<dev>/device/rescan`) and, when the device is larger than the filesystem, runs `resize2fs` on the mounted filesystem.

Tests in `ansible/tests` cover finding by unit, the blank check (a disk with a filesystem is never formatted), the fstab line and growing.

## Placement: the catalog and the services file

- A catalog entry (`meta/console.yml`) may list **paths**: each with a key, a label, its default path on the system disk and its folder name on a data disk. The catalog's examples: PostgreSQL's data directory (default `/opt/postgres/data`, folder `postgres`), Docker's data root (default `/var/lib/docker`, folder `docker`), the GitHub runner's work folder, and nginx logs (nginx isn't in the catalog today). Folder names are unique across the catalog, checked by the catalog's test, so services sharing a disk never share a folder.
- A path placed on a disk is `<mount point>/<folder>`, for example `/mnt/data/postgres`. The role gets it as a variable (`postgres_data_dir`, `docker_data_root`) and creates the folder with its own owner and mode; unplaced, the variable is the default and nothing changes for today's installs.
- The services file records each placed path by disk name (`paths: { data: data }` under the service); a path not listed is on the system disk.
- **Only at install.** Editing an installed service keeps `paths` as installed, like a `fixed` input. No change moves data: a services change that would change a path of an installed service is refused on the server.

## Console

### The Disks card (Settings tab, beside Size)

- One row for the system disk and one per data disk: name and size, mount point, used % and the fill date, and the services with paths on it (as chips: "PostgreSQL data directory").
- **Use and fill date** come from the daily size check (`size_check`, `SizeSample`), matched by mount point: the system disk is `/`, a data disk its mount point. The fill date is the Sizes card's estimate at the last 90 days' rate. Before the first sample: "Not measured yet". The card's header has when it was measured and Download CSV (the `sizes` CSV, moved from the Sizes card).
- **System disk:** its size comes from the instance file; it grows with the Size card, so its row links there and has no Grow or Remove.
- **Add disk:** name, size in GB and mount point. Refused on the server, with the reason on the field: a name in use on the instance, or not matching the pattern; a size under 1 GB; a mount point that isn't absolute and normalised, is `/`, is or is inside a system folder (`/bin`, `/boot`, `/dev`, `/etc`, `/home`, `/lib`, `/lib64`, `/opt`, `/proc`, `/root`, `/run`, `/sbin`, `/sys`, `/tmp`, `/usr`, `/var`), or is, contains or is inside another disk's mount point; no free unit. The capacity check runs as for Resize.
- **Grow:** a larger size only; a smaller or equal one is refused with "a disk can grow, never shrink".
- **Remove:** refused while any service in main's services file has a path on the disk; the button is disabled, naming why. Otherwise it confirms in a dialog saying the apply deletes the disk and everything on it.
- Each of the three writes the instance file (and, for Add and Remove, where the mount point is kept: see Open questions) and **opens a pull request**, approved and applied like Resize. While one is open, its disk shows Adding, Growing or Removing with a link to the pull request.

### Sizes moves to the Disks card

- The Sizes card (`_sizes.html.erb`) comes off the Services tab. Its filesystem rows are the Disks card's use and fill dates; its database rows are already on the PostgreSQL tab, which doesn't change.
- The rail's Disk signal (`disk_signal`), and the instance list's disk chip that uses it, link to the Settings tab's Disks card (`tab: "settings"`, `anchor: "disks_heading"`) in every state, not measured included.
- The disk-fill alert (`Alerts::CheckJob#check_sizes`) ends "See <instance>'s Disks card on its Settings tab."

### Request instance

- An optional **Data disks** section after size and image: rows of name, size and mount point, with Add disk and a remove button per row, checked as Add disk is. None by default.
- The disks are written in the same instance file, and the Services step's path dropdowns list them.

### The service install dialog

- For a service with paths, a **Storage** section lists each path with a disk dropdown: System disk (the default) and each data disk, each with its mount point. Under it, the path it will use.
- A dependency added with the service (Docker with PostgreSQL) shows its paths too.
- Editing an installed service shows each path's disk and full path read-only.

## Out of scope

- Moving a running service's data between disks.
- Renaming or shrinking a disk.
- Grow, add or remove for the system disk beyond what Resize does.

## Open questions

1. **ADR 0017 and the Persistent volumes issues.** ADR 0017 (Proposed), FR-7.1 to FR-7.4, VOLUMES-SPIKE, VOLUMES-MOCKUPS, VOLUME-DISKS, VOLUME-ROLES and VOLUME-REBUILD describe volumes as standalone `vsphere_virtual_disk`s with `prevent_destroy`, kept when the instance is rebuilt or retired, mounted at `/srv/<name>` by label, and deleted only with the name typed and a fresh second factor. DATA-DISKS as decided uses `disk` blocks in `modules/vm`, a chosen mount point, and deletes the VMDK on Remove after a confirm, so retiring or replacing the VM deletes its data disks too. How the two relate is the owner's to decide; this spec changes none of them.
2. **Where the mount point lives.** Terraform needs name, size and unit; Ansible needs name, unit and mount point. Proposed: the instance file carries `data_disks` for Terraform and the services file a `data_disks` list of `{ name, unit, mount }`, both written by the one pull request.
3. **Unmounting before Remove.** Terraform deletes the disk while the guest still has it mounted. Proposed: before the Terraform apply of a Remove disk, the worker runs the `data_disks` step with that disk marked removed (unmount, drop its fstab line), and stops the apply if the unmount fails.
4. **`enable_disk_uuid` on existing instances.** Turning it on for a running VM needs a power cycle. Set it for new instances only, or power off with Resize's confirmation on the first disk change?
5. **Other filesystems.** The size check also reads filesystems that are neither disk (such as `/boot/efi`). The card leaves them out, as drawn; the CSV keeps them.
6. **No data disks.** The install dialog's Storage section is left out when the instance has only its system disk (not drawn).
7. **Remove's confirm.** The dialog asks no typed name; the pull request's approval takes the second factor, as every approval does.
