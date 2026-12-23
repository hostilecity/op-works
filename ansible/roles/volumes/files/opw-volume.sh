#!/bin/sh
# One volume on this instance (VOLUME-DISKS, ADR 0017): opw-volume <name> <unit>. Finds its disk at its SCSI unit on the
# controller that holds the system disk (modules/vm attaches every volume there). The unit is the disk's SCSI target, as
# the guest's /dev/disk/by-path names it (...-scsi-<host>:<channel>:<target>:0): 1 to 6 or 8 to 15. The vSphere
# provider's unit_number skips the controller's own target 7, so modules/vm gives targets 8 to 15 as unit_numbers 7 to
# 14; the console and this script number them as targets throughout. formats it ext4 with the label
# opw-<name> only when it is blank, mounts it by label at /srv/<name> with nofail, and grows its filesystem to the disk,
# online. Prints "changed" when it changed anything. Run as root by the volumes role and by cloud-init at first boot;
# the name and unit come from the instance file, and are checked again here.
#
# Blank means all of: no partitions, blkid finding nothing (exit 2), wipefs listing no signature, and the first and
# last MiB reading as zeros. Anything else (a filesystem, a partition table, a signature blkid finds ambivalent, a read
# error) is never formatted: a disk that isn't ext4 labelled opw-<name> stops the run instead. One run at a time.
# OPW_VOLUME_ROOT prefixes the paths it reads and writes, for its tests (ansible/tests/test_opw_volume.py) only.
set -eu

root=${OPW_VOLUME_ROOT:-}
name=$1
unit=$2

fail() {
  echo "opw-volume: $*" >&2
  exit 1
}

case $name in
  *[!a-z0-9-]* | "" | [!a-z]* | *-) echo "opw-volume: $name isn't a volume name" >&2; exit 2 ;;
esac
if [ "${#name}" -gt 12 ]; then echo "opw-volume: $name is longer than 12 characters" >&2; exit 2; fi
case $unit in
  [1-6] | 8 | 9 | 1[0-5]) ;;
  *) echo "opw-volume: $unit isn't a volume's SCSI unit" >&2; exit 2 ;;
esac

label="opw-$name"
mount_point="/srv/$name"
changed=""

mkdir -p "$root/run"
exec 9> "$root/run/opw-volume.lock"
flock 9

# A disk attached since boot: the kernel sees it once its SCSI host is rescanned. (A grown one: once the disk itself is,
# below.)
udevadm settle
for scan in "$root"/sys/class/scsi_host/host*/scan; do
  if [ -e "$scan" ]; then echo "- - -" > "$scan"; fi
done
udevadm settle

# The system disk: the whole disk under /, through a partition, or LVM or a mapper and its partition.
device=$(findmnt -no SOURCE /)
steps=0
while [ "$(lsblk -dno TYPE "$device")" != "disk" ]; do
  parent=$(lsblk -no PKNAME "$device" | head -n 1)
  steps=$((steps + 1))
  if [ -z "$parent" ] || [ "$steps" -gt 4 ]; then fail "can't find the system disk under /"; fi
  device="$root/dev/$parent"
done
system_disk=$(readlink -f "$device")

# Its controller, by its path: <pci address>-scsi-<host>:<channel>:0:0.
prefix=""
for link in "$root"/dev/disk/by-path/*-scsi-*:0:0; do
  if [ -L "$link" ] && [ "$(readlink -f "$link")" = "$system_disk" ]; then
    prefix=${link%0:0}
    break
  fi
done
[ -n "$prefix" ] || fail "can't find the system disk's SCSI controller"

link="$prefix$unit:0"
[ -L "$link" ] || fail "no disk at SCSI unit $unit on the system disk's controller, for $name"
disk=$(readlink -f "$link")
[ "$disk" != "$system_disk" ] || fail "SCSI unit $unit is the system disk"
[ "$(lsblk -dno TYPE "$disk")" = "disk" ] || fail "$disk, at SCSI unit $unit, isn't a whole disk"

# A grown disk's new size, without a reboot.
rescan="$root/sys/class/block/$(basename "$disk")/device/rescan"
if [ -e "$rescan" ]; then echo 1 > "$rescan"; fi

# Whether the MiB from 512-byte sector $1 reads as zeros.
zeros() {
  dd if="$disk" bs=512 skip="$1" count=2048 2> /dev/null | cmp -s -n 1048576 - /dev/zero
}

blank() {
  [ "$(lsblk -no NAME "$disk" | wc -l)" -eq 1 ] || return 1
  found=0
  blkid -p "$disk" > /dev/null 2>&1 || found=$?
  [ "$found" -eq 2 ] || return 1
  signatures=$(wipefs -n --noheadings "$disk") || return 1
  [ -z "$signatures" ] || return 1
  size=$(blockdev --getsize64 "$disk") || return 1
  [ "$size" -ge 2097152 ] || return 1
  zeros 0 && zeros $((size / 512 - 2048))
}

# How many disks carry the label, as udev last read them: into labelled. Called in this shell, so a failure stops it.
count_labelled() {
  labels=$(lsblk -rno LABEL) || fail "lsblk couldn't list the disks' labels"
  labelled=$(printf '%s\n' "$labels" | grep -cxF "$label" || true)
}

# Nothing is mounted over files already there, and nothing is formatted for such a mount point.
if ! findmnt -rn "$mount_point" > /dev/null && [ -d "$root$mount_point" ] && [ -n "$(ls -A "$root$mount_point")" ]; then
  fail "$mount_point isn't empty: nothing is mounted over it"
fi

if blank; then
  count_labelled
  [ "$labelled" -eq 0 ] || fail "another disk is labelled $label already: $disk was left blank"
  mkfs.ext4 -q -L "$label" "$disk"
  udevadm settle
  changed=yes
fi

found_type=$(blkid -p -o value -s TYPE "$disk" 2> /dev/null || true)
found_label=$(blkid -p -o value -s LABEL "$disk" 2> /dev/null || true)
if [ "$found_type" != "ext4" ] || [ "$found_label" != "$label" ]; then
  fail "the disk at SCSI unit $unit holds ${found_type:-something} labelled ${found_label:-nothing}, not ext4 labelled $label: left alone"
fi
count_labelled
[ "$labelled" -eq 1 ] || fail "more than one disk is labelled $label: nothing is mounted by it"

fstab="$root/etc/fstab"
line="LABEL=$label $mount_point ext4 defaults,nofail 0 2"
if ! grep -qxF "$line" "$fstab"; then
  if grep -q "^LABEL=${label}[[:space:]]" "$fstab" || grep -q "[[:space:]]${mount_point}[[:space:]]" "$fstab"; then
    fail "/etc/fstab already mounts $label or $mount_point otherwise: left alone"
  fi
  printf '%s\n' "$line" >> "$fstab"
  changed=yes
fi

if ! findmnt -rn "$mount_point" > /dev/null; then
  mkdir -p "$root$mount_point"
  mount "$mount_point"
  changed=yes
fi
[ "$(readlink -f "$(findmnt -no SOURCE "$mount_point")")" = "$disk" ] || fail "$mount_point is mounted from another disk than SCSI unit $unit's"

# The folder underneath, which opw-volume-unmount --prove closed (chattr +i) so nothing was written there meanwhile: open
# again, now that the volume is over it. Looked at through a mount of the system disk's /srv alone, in a mount namespace of
# its own, which goes with its last process: this machine's mounts never have it. The volume is mounted and works either
# way, so nothing here stops the run: the next one tries again.
below="$root/run/opw-volume.below"
# shellcheck disable=SC2016 # its own arguments
if mkdir -p "$below" && opened=$(unshare --mount --propagation private /bin/sh -c '
  mount --bind "$1" "$2" || exit 1
  case $(lsattr -d "$2/$3" 2> /dev/null | cut -d" " -f1) in
    *i*) chattr -i "$2/$3" && echo opened ;;
  esac
' sh "$root/srv" "$below" "$name"); then
  if [ -n "$opened" ]; then changed=yes; fi
else
  echo "opw-volume: couldn't open $mount_point on the system disk again; the volume is mounted all the same" >&2
fi
rmdir "$below" 2> /dev/null || true

before=$(dumpe2fs -h "$disk" 2> /dev/null | sed -n 's/^Block count:[[:space:]]*//p')
resize2fs "$disk" > /dev/null || fail "resize2fs couldn't grow $mount_point's filesystem"
after=$(dumpe2fs -h "$disk" 2> /dev/null | sed -n 's/^Block count:[[:space:]]*//p')
if [ "$before" != "$after" ]; then changed=yes; fi

if [ -n "$changed" ]; then echo changed; fi
