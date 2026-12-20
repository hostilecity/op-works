#!/bin/sh
# One volume on this instance (VOLUME-DISKS, ADR 0017): opw-volume <name> <unit>. Finds its disk by its SCSI unit on the
# first controller, formats it ext4 with the label opw-<name> only when it is blank (no filesystem or partition-table
# signature and no partitions; a disk with anything on it is never formatted), mounts it by label at /srv/<name> with
# nofail, and grows its filesystem to the disk, online. Prints "changed" when it changed anything. Run as root by the
# volumes role; the name and unit come from the instance file through the inventory, checked again here.
set -eu

name=$1
unit=$2
case $name in
  *[!a-z0-9-]* | "" | -* | *-) echo "opw-volume: $name isn't a volume name" >&2; exit 2 ;;
esac
if [ "${#name}" -gt 12 ]; then echo "opw-volume: $name is longer than 12 characters" >&2; exit 2; fi
case $unit in
  [1-6] | 8 | 9 | 1[0-5]) ;;
  *) echo "opw-volume: $unit isn't a volume's SCSI unit" >&2; exit 2 ;;
esac

label="opw-$name"
mount_point="/srv/$name"
changed=""

found=$(find /dev/disk/by-path -name "*-scsi-0:0:$unit:0" 2>/dev/null)
if [ -z "$found" ] || [ "$(printf '%s\n' "$found" | wc -l)" -ne 1 ]; then
  echo "opw-volume: no single disk at SCSI unit $unit for $name" >&2
  exit 1
fi
disk=$(readlink -f "$found")

# A grown disk's new size, without a reboot.
echo 1 > "/sys/class/block/$(basename "$disk")/device/rescan"

if [ "$(lsblk -n -o TYPE "$disk" | grep -c part || true)" -eq 0 ] && ! blkid -p "$disk" > /dev/null 2>&1; then
  mkfs.ext4 -q -L "$label" "$disk"
  changed=yes
fi

found_label=$(blkid -p -o value -s LABEL "$disk" || true)
found_type=$(blkid -p -o value -s TYPE "$disk" || true)
if [ "$found_type" != "ext4" ] || [ "$found_label" != "$label" ]; then
  echo "opw-volume: the disk at SCSI unit $unit holds ${found_type:-something} labelled ${found_label:-nothing}, not ext4 labelled $label: left alone" >&2
  exit 1
fi

if [ ! -d "$mount_point" ]; then
  mkdir -p "$mount_point"
  changed=yes
fi

line="LABEL=$label $mount_point ext4 defaults,nofail 0 2"
if ! grep -qxF "$line" /etc/fstab; then
  if grep -q "^LABEL=${label}[[:space:]]" /etc/fstab || grep -q "[[:space:]]${mount_point}[[:space:]]" /etc/fstab; then
    echo "opw-volume: /etc/fstab already mounts $label or $mount_point otherwise: left alone" >&2
    exit 1
  fi
  printf '%s\n' "$line" >> /etc/fstab
  changed=yes
fi

if ! findmnt -rn "$mount_point" > /dev/null; then
  mount "$mount_point"
  changed=yes
fi

before=$(dumpe2fs -h "$disk" 2>/dev/null | sed -n 's/^Block count:[[:space:]]*//p')
resize2fs "$disk" > /dev/null 2>&1
after=$(dumpe2fs -h "$disk" 2>/dev/null | sed -n 's/^Block count:[[:space:]]*//p')
if [ "$before" != "$after" ]; then changed=yes; fi

if [ -n "$changed" ]; then echo changed; fi
