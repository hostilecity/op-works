#!/bin/sh
# Before a volume's Delete is applied (VOLUME-DISKS, ADR 0017): opw-volume-unmount <name> [<folder>...]. Unmounts every mount of the
# volume's filesystem (LABEL=opw-<name>), at /srv/<name> or anywhere else, and drops its fstab line, as opw-volume
# writes it, so Terraform detaches a disk nothing uses. It refuses, changing nothing, when fstab mounts the label
# otherwise, mounts its disk by any other name (UUID, device path, by-id), or binds or mounts anything from or into
# /srv/<name> (a line left behind would stop the next boot); when no disk has the label though fstab mounts it; when the
# mounts can't be listed; or when /srv/<name> is mounted from anything else (a bind, NFS or another disk: left alone).
# It also refuses while any of the folders (the catalog's placeable paths' folders, VOLUME-ROLES) holds anything at
# /srv/<name>/<folder>: a service's data, placed there at install, even one no services file names any more; and, given
# folders, while the label's disk isn't itself mounted at /srv/<name>, where they could be read.
# It stops when an unmount fails (something has files open on it) or anything of the label is still mounted after: the
# worker then applies nothing. fstab keeps its mode, owner and SELinux context, and systemd reads it again. Prints
# "changed" when it changed anything. The same lock as opw-volume. OPW_VOLUME_ROOT prefixes the paths it reads and
# writes, for its tests (ansible/tests/test_opw_volume.py) only.
set -euf

root=${OPW_VOLUME_ROOT:-}
name=$1
shift

fail() {
  echo "opw-volume-unmount: $*" >&2
  exit 1
}

case $name in
  *[!a-z0-9-]* | "" | [!a-z]* | *-) echo "opw-volume-unmount: $name isn't a volume name" >&2; exit 2 ;;
esac
if [ "${#name}" -gt 12 ]; then echo "opw-volume-unmount: $name is longer than 12 characters" >&2; exit 2; fi

label="opw-$name"
mount_point="/srv/$name"
for folder in "$@"; do
  case /$folder/ in
    *//* | */./* | */../* | *[!a-z0-9._/-]*) echo "opw-volume-unmount: $folder isn't a catalog folder" >&2; exit 2 ;;
  esac
done
fstab="$root/etc/fstab"
line="LABEL=$label $mount_point ext4 defaults,nofail 0 2"
changed=""

mkdir -p "$root/run"
exec 9> "$root/run/opw-volume.lock"
flock 9

resolve() {
  readlink -f "$1" 2> /dev/null || printf '%s\n' "$1"
}

# The label's device, as the kernel names it: empty when no disk has the label.
device=$(blkid -L "$label" 2> /dev/null) || device=""
if [ -n "$device" ]; then device=$(resolve "$device"); fi
if [ -z "$device" ] && grep -qxF "$line" "$fstab"; then
  fail "no disk has the label $label, though /etc/fstab mounts it: left alone"
fi

# fstab first: only opw-volume's own line may name the disk, the label or the mount point.
while read -r source target _rest; do
  case $source in "" | "#"*) continue ;; esac
  if [ "$source" = "LABEL=$label" ]; then
    [ "$target" = "$mount_point" ] && continue
    fail "/etc/fstab mounts $label otherwise than opw-volume writes it: left alone"
  fi
  case $source/ in "$mount_point"/*) fail "/etc/fstab binds $source, on $label, at $target: left alone" ;; esac
  case ${target:-}/ in "$mount_point"/*) fail "/etc/fstab mounts $source at $target, on $label: left alone" ;; esac
  [ -n "$device" ] || continue
  case $source in
    UUID=*) found=$(blkid -U "${source#UUID=}" 2> /dev/null) || found="" ;;
    PARTUUID=* | PARTLABEL=* | LABEL=*) found=$(blkid -t "$source" -o device 2> /dev/null) || found="" ;;
    /*) found=$source ;;
    *) found="" ;;
  esac
  if [ -n "$found" ] && [ "$(resolve "$found")" = "$device" ]; then
    fail "/etc/fstab mounts $label's disk as $source at $target: left alone"
  fi
done < "$fstab"

# Each mount's target, decoded (findmnt -r writes a space as \x20), and source, a bind's without its [/subfolder].
listed() {
  table=$(findmnt -rn -o TARGET,SOURCE) || fail "couldn't list the mounts: nothing was unmounted"
}
# The targets mounted from the label's disk.
of_label() {
  [ -n "$device" ] || return 0
  printf '%s\n' "$table" | while read -r target source; do
    [ -n "${source:-}" ] || continue
    if [ "$(resolve "${source%%\[*}")" = "$device" ]; then env printf '%b\n' "$target"; fi
  done
}

listed
at_point=$(printf '%s\n' "$table" | while read -r target source; do
  if [ "$(env printf '%b' "$target")" = "$mount_point" ]; then resolve "${source%%\[*}"; fi
done)
if [ -n "$at_point" ] && { [ -z "$device" ] || [ "$at_point" != "$device" ]; }; then
  fail "$mount_point is mounted from $at_point, not $label's disk: left alone"
fi

# A service's data placed on the volume: left alone, with the volume mounted. Its folders are read only where the
# label's disk itself is mounted at /srv/<name> (not a bind of a folder on it): a volume that isn't mounted there, or is
# mounted elsewhere, would show an empty folder on the system disk, and its Delete would destroy the data. No disk has
# the label: nothing of the volume's filesystem is there to check, or to unmount.
if [ "$#" -gt 0 ] && [ -n "$device" ]; then
  at_source=$(printf '%s\n' "$table" | while read -r target source; do
    if [ "$(env printf '%b' "$target")" = "$mount_point" ]; then printf '%s\n' "$source"; fi
  done)
  if [ "$at_point" != "$device" ] || [ "$at_source" != "${at_source%%\[*}" ]; then
    fail "can't check its data: $label isn't mounted at $mount_point: left alone"
  fi
  for folder in "$@"; do
    path="$root$mount_point/$folder"
    if [ -d "$path" ]; then
      found=$(ls -A "$path") || fail "couldn't read $mount_point/$folder: left alone"
      [ -z "$found" ] || fail "$mount_point/$folder holds a service's data: left alone"
    elif [ -e "$path" ] || [ -L "$path" ]; then
      fail "$mount_point/$folder isn't a folder: left alone"
    fi
  done
fi

# Deepest first, so a mount inside another comes off before it.
targets=$(of_label | LC_ALL=C sort -r)
while IFS= read -r target; do
  [ -n "$target" ] || continue
  umount "$target" || fail "couldn't unmount $target: something still uses it"
  changed=yes
done << TARGETS
$targets
TARGETS
listed
left=$(of_label)
if [ -n "$left" ]; then fail "$label is still mounted at $(printf '%s' "$left" | tr '\n' ' ')"; fi

if grep -qxF "$line" "$fstab"; then
  new="$fstab.opw-new"
  { grep -vxF "$line" "$fstab" || true; } > "$new" || fail "couldn't write $fstab"
  chmod --reference="$fstab" "$new" || fail "couldn't keep $fstab's mode"
  chown --reference="$fstab" "$new" || fail "couldn't keep $fstab's owner"
  if command -v selinuxenabled > /dev/null 2>&1 && selinuxenabled; then
    chcon --reference="$fstab" "$new" || fail "couldn't keep $fstab's SELinux context"
  fi
  mv "$new" "$fstab" || fail "couldn't replace $fstab"
  if command -v systemctl > /dev/null 2>&1; then systemctl daemon-reload || fail "dropped $label's fstab line, but systemd couldn't read fstab again"; fi
  changed=yes
fi

if [ -n "$changed" ]; then echo changed; fi
