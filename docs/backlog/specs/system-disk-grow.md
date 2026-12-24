# SYSTEM-DISK-GROW: the console grows a system disk's filesystem

Implementation details for the GitHub issue with this key. Requirements: FR-2.3, FR-7.1. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

## What the owner said (2026-12-23)

> `Its filesystem needs growing by hand afterwards.` when growing a disk, i need this to be fully automated by the console

## What happens

1. **Before.** The daily size check reads what is behind the root filesystem and keeps it on the instance (`instances.system_disk`, `SystemDisk`). When it can't be grown, the reason takes the Grow button's place: "Can't grow: partition sda2 is in the way".
2. **At the apply,** among the Final checks, it is read again, before the merge. A reason found then stops the change with nothing done, and it waits for approval again. An instance that is off or can't be reached isn't stopped: its filesystem's own run says what became of it.
3. **After the apply,** `Runs::SystemDiskJob` runs `ansible/system_disk.yml` on the instance: the change's step "Grow the filesystem", a run of its own. It ends by reading the disk again, and starts a size check, so the card shows the new size.

It is one run at a time on an instance, with every other Ansible run, and follows the host key rule. It isn't started from the tab while a volume's change, a rebuild or a switch of maintenance holds the instance. It restarts nothing, so the console's own instance is included.

## The guest's script

`ansible/roles/system_disk/files/opw-system-disk.py`. It never shrinks or moves anything, and running it again changes nothing.

| Behind root | What it does |
|---|---|
| Nothing (no partition table, or root is last) | Makes the partition longer, then the filesystem (ext4 or XFS) |
| Nothing, with LVM | The partition, the physical volume, the logical volume, the filesystem. Space the volume group had free before stays free |
| Only swap, in a partition of its own or in an extended one | Takes the swap partition away, makes root longer, then makes a swap file of the same size, `/swapfile-opw` |
| Anything else | Refused |

Also refused: RAID, encryption, another filesystem, a volume group on more than one disk, a DOS partition table past 2 TB, and swap that is encrypted, used for hibernation, or on a system whose boot files aren't made by initramfs-tools.

**Swap goes in an order that is safe to stop anywhere,** and to start from. Each step is on disk before the next, and a journal (`/var/lib/opw/system-disk.json`) lets the next run finish:

1. The partition table is saved in `/var/lib/opw/system-disk.table`, and shown in the run's log.
2. The swap file is made and turned on, when root has room for it and 200 MB more. So the instance is never without swap.
3. fstab names the swap file, with `nofail`. The swap partition is turned off.
4. The boot files stop looking for the swap partition (`RESUME=none`, `update-initramfs`).
5. One write of the partition table takes the swap partition out, and its extended partition, and makes root longer.
6. The kernel is told, and the filesystem grows.

**Whatever fails before step 5 is put back as it was.** After it, the next run finishes.

**When root is too full for the swap file,** the file and step 4 come last. The instance then has no swap while root grows, what is swapped out must fit in memory, and a restart in between waits half a minute for the old partition. It is refused when it doesn't fit.

## Before the first one on an instance that matters

The first run is to be on `fleet`, which has no database backup behind it. So:

1. Take a snapshot of it in ESXi, without its memory. The run only signs in to the instance, so a snapshot doesn't stop it. **A snapshot does stop ESXi from making the disk itself bigger,** so take it after the Grow, not before.
2. Press **Grow filesystem**, and check the size on its Disks tab and that the app works.
3. Restart it once, while the snapshot is there. That is the one thing no test has shown.
4. Remove the snapshot. Until then, leave its other changes: Terraform may see another disk file.

## The card

| When | Words |
|---|---|
| Its run is going | Growing its filesystem… Details |
| Its run failed | Filesystem not grown. Details, Retry |
| 1 GB or more of the disk isn't used, as after a Grow from before this | More space to use since it grew, Grow filesystem |
| The same, instance off | More space to use once web-1 is on |

## Proven

`ansible/tests/real_system_disk.py`, in Infra CI's "Volume scripts on real mounts": every layout above on loop devices, online, `fleet`'s own to the sector among them. Each is killed after every step, with and without a loss of power, then finished by the next run. After each, what a boot goes by is checked: the boot loader's code, the bootable partition, fstab, and what the boot files wait for. **It boots nothing.**

## Not here

- Undoing the swap file.
- `guest_grows_disk` and the images' own `grow-root` timer stay. They do no harm: both take the same lock on the disk.
