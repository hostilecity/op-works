# SYSTEM-DISK-GROW: the console grows a system disk's filesystem

Implementation details for the GitHub issue with this key. Requirements: FR-2.3, FR-7.1. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21).

## What the owner said (2026-12-23)

> `Its filesystem needs growing by hand afterwards.` when growing a disk, i need this to be fully automated by the console

## What happens

1. **Before.** The daily size check reads what is behind the root filesystem and keeps it on the instance (`instances.system_disk`, `SystemDisk`). When it can't be grown, the reason takes the Grow button's place: "Can't grow: partition sda2 is in the way".
2. **At the apply,** among the Final checks, it is read again, before the merge. A reason found then stops the change with nothing done, and it waits for approval again. An instance that is off or can't be reached isn't stopped: its filesystem's own run says what became of it. That run leaves a swap partition where it is unless the approval said that it moves, and Grow filesystem on the Disks tab, which says so, starts it.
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
4. The boot files stop looking for the swap partition (`RESUME=none`, `update-initramfs`), and each is read (`lsinitramfs`).
5. One write of the partition table takes the swap partition out, and its extended partition, and makes root longer.
6. The kernel is told, and the filesystem grows.

**Whatever fails before step 5 is put back.** So is what an earlier run left halfway, when this one is refused. Only the script's own lines in fstab and the resume file are touched: someone else may have added one meanwhile, such as a volume's. After step 5, the next run finishes.

**Every boot file must be readable before the first change** (`lsinitramfs`, each `/boot/initrd.img-*`). A leftover there, such as `initrd.img-old.new`, stops it by its name with nothing done, and the daily check already says so.

**A run that is killed may leave `update-initramfs` at work.** It holds the script's own lock too, so the next run waits for it.

**It holds apt's and dpkg's locks** from before the first change until after the last, and stops with nothing done while they are taken ("apt is installing something now: try again later"). A kernel update at the same moment would write the same boot files.

**When root is too full for the swap file,** the file and step 4 come last. The instance then has no swap while root grows, what is swapped out must fit in memory, and a restart in between waits half a minute for the old partition. It is refused when it doesn't fit.

## Before the first one on an instance that matters

The first run that matters is on `fleet`, which has no database backup. So:

1. **Try it on `testbox` first:** Grow its system disk, then restart it once. It is built from the console's image and has no swap partition, so it proves the simple path only. `fleet` is the first instance whose swap is moved.
2. **Check `fleet`'s boot files.** This must print nothing:

   ```sh
   ssh engineer@<its DNS name> 'for f in /boot/initrd.img-*; do sudo lsinitramfs "$f" >/dev/null 2>&1 || echo "$f"; done'
   ```

   One it names can't be read. The run would refuse beside it, with nothing done: remove it if it is a leftover, or make it again.
3. **Dump `fleet`'s database to another machine:** `ssh engineer@<its DNS name> 'sudo docker exec postgres pg_dumpall --username=postgres' > fleet.sql`. Going back to a snapshot also takes back everything written since. The file holds the data and password hashes, so keep it safe.
4. **Take a snapshot of it in ESXi,** without its memory. The run only signs in to the instance, so a snapshot doesn't stop it. It does stop ESXi from making the disk itself bigger, so take it after the Grow, not before.
5. Press **Grow filesystem**. Check the size on its Disks tab, and that the app works.
6. **Restart it once,** while the snapshot is there.
7. Remove the snapshot. Until then, leave its other changes: Terraform may see another disk file.

## Said before

"Its swap partition becomes a swap file" stands in the Grow dialog, on the change while it waits for approval, and beside Grow filesystem. The change keeps whether it said so (`moves_swap`). When the disk is first read at the apply, and swap is in the way, the change waits for approval again. When it couldn't be read then, the disk grows, and its filesystem's run stops before it moves swap: the first press of Retry or Try again reads the disk and stops there too, and the next one, from a page that says it, moves it.

## The card

| When | Words |
|---|---|
| Its run is going | Growing its filesystem… Details |
| Its run failed | Filesystem not grown. Details, Retry |
| 1 GB or more of the disk isn't used, as after a Grow from before this | More space to use since it grew, Grow filesystem |
| The same, instance off | More space to use once web-1 is on |

## Proven

`ansible/tests/real_system_disk.py`, in Infra CI's "Volume scripts on real mounts": every layout above on loop devices, online, `fleet`'s own to the sector among them. Root on LVM on a disk with no partition table is there too. Each is killed after every step, with and without a loss of power, then finished by the next run. After each, what a boot goes by is checked: the boot loader's code, the bootable partition, fstab, and what the boot files wait for. **It boots nothing.**

## Not here

- Undoing the swap file.
- `guest_grows_disk` and the images' own `grow-root` timer stay. They do no harm: both take the same lock on the disk.
