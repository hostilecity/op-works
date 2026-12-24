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

**Swap goes in an order that is safe to stop anywhere.** Each step is on disk before the next, and a journal (`/var/lib/opw/system-disk.json`) lets the next run finish:

1. fstab names the swap file, with `nofail`, so a boot in between goes on without swap.
2. Swap is turned off, only when what is swapped out fits in memory. That is checked when it is done, so it can fail then; nothing has changed by that point.
3. One write of the partition table takes swap out and makes root longer.
4. The kernel is told, the filesystem grows, the swap file is made and turned on.
5. initramfs-tools stops looking for the old swap partition (`RESUME=none`). Until then a boot waits for it for up to half a minute.

If the table can't be written, fstab and swap are put back as they were.

**While it moves swap, the instance has none.** That takes as long as growing the filesystem and writing the swap file.

## The card

| When | Words |
|---|---|
| Its run is going | Growing its filesystem… Details |
| Its run failed | Filesystem not grown. Details, Retry |
| 1 GB or more of the disk isn't used, as after a Grow from before this | More space to use since it grew, Grow filesystem |
| The same, instance off | More space to use once web-1 is on |

## Proven

`ansible/tests/real_system_disk.py`, in Infra CI's "Volume scripts on real mounts": every layout above on loop devices, online. The swap case is killed after each step, with and without a loss of power, then finished by the next run. It doesn't boot anything: that a real instance boots in between is by design, not by a test.

## Not here

- Undoing the swap file.
- `guest_grows_disk` and the images' own `grow-root` timer stay. They do no harm: both take the same lock on the disk.
