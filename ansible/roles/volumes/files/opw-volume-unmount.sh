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
# worker then applies nothing.
#
# --prove, before a volume is detached (VOLUME-DELETE-ATTACHED): umount succeeds while a container still has the volume in
# a mount namespace of its own, so after it the device is opened exclusively, which the kernel refuses while anything has
# it. Whoever does is named. And before it, the folder underneath, /srv/<name> on the system disk, is made unwritable
# (chattr +i), so nothing written there afterwards fills the system disk unseen; one that isn't empty stops it, still
# mounted. opw-volume opens the folder again once the volume is mounted there. A volume whose disk isn't there can't be
# proven: refused. --again: this change unmounted it before, so with folders to check it needn't be mounted.
#
# fstab keeps its mode, owner and SELinux context, and systemd reads it again. Prints
# "changed" when it changed anything. The same lock as opw-volume. OPW_VOLUME_ROOT prefixes the paths it reads and
# writes, for its tests (ansible/tests/test_opw_volume.py) only.
set -euf

root=${OPW_VOLUME_ROOT:-}
prove=""
again=""
while :; do
  case ${1:-} in
    --prove) prove=yes ;;
    --again) again=yes ;;
    *) break ;;
  esac
  shift
done
name=${1:-}
[ "$#" -eq 0 ] || shift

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
if [ -n "$prove" ] && [ -z "$device" ]; then fail "no disk has the label $label, so whether anything uses it can't be told: left alone"; fi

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
if [ -n "$again" ] && [ -z "$(of_label)" ]; then set --; fi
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

# The folder underneath, through a mount of the system disk's /srv alone, where nothing is mounted over it. That mount is
# this script's own (private, so it reaches no other) and goes again whatever happens.
below="$root/run/opw-volume.below"
close_below() {
  if [ -d "$below" ]; then
    umount "$below" 2> /dev/null || true
    rmdir "$below" 2> /dev/null || true
  fi
}
if [ -n "$prove" ]; then
  trap close_below EXIT
  mkdir -p "$below" "$root/srv"
  mount --bind "$root/srv" "$below" || fail "couldn't look under $mount_point: left alone"
  mount --make-private "$below" || fail "couldn't look under $mount_point: left alone"
  mkdir -p "$below/$name" || fail "couldn't make $mount_point on the system disk: left alone"
  found=$(ls -A "$below/$name") || fail "couldn't read $mount_point on the system disk: left alone"
  [ -z "$found" ] || fail "$mount_point on the system disk, under the volume, isn't empty: left alone. Unmount the volume by hand, empty that folder, then mount it again"
  chattr +i "$below/$name" || fail "couldn't close $mount_point on the system disk: left alone"
  close_below
  [ ! -d "$below" ] || fail "couldn't unmount $below: left alone"
fi

# Who a process is: its container's name, else its own.
who() {
  container=$(grep -oE '[0-9a-f]{64}' "$root/proc/$1/cgroup" 2> /dev/null | head -n 1) || container=""
  if [ -n "$container" ]; then
    called=$(timeout 10 docker inspect -f '{{.Name}}' "$container" 2> /dev/null) || called=""
    called=${called#/}
    printf 'the container %s\n' "${called:-$(printf '%.12s' "$container")}"
  else
    printf '%s (process %s)\n' "$(cat "$root/proc/$1/comm" 2> /dev/null || echo 'a process')" "$1"
  fi
}
# Up to three of them, each once, from process ids: "a, b and more".
named() {
  while read -r pid; do who "$pid"; done | sort -u | {
    list=""
    count=0
    while IFS= read -r one; do
      count=$((count + 1))
      if [ "$count" -le 3 ]; then list="$list${list:+, }$one"; fi
    done
    [ "$count" -le 3 ] || list="$list and more"
    printf '%s' "$list"
  }
}
# The processes with something open under a folder, as this mount namespace sees it.
users_of() {
  find "$root/proc" -mindepth 2 -maxdepth 3 -type l \( -path '*/fd/*' -o -name cwd -o -name root -o -name exe \) \( -lname "$1" -o -lname "$1/*" \) 2> /dev/null |
    sed -n "s|^$root/proc/\([0-9][0-9]*\)/.*|\1|p" | sort -un
}
# The processes in whose mount namespace the volume is mounted.
holders() {
  number=$(lsblk -dno MAJ:MIN "$device" | tr -d ' ') || number=""
  [ -n "$number" ] || return 0
  find "$root/proc" -mindepth 2 -maxdepth 2 -name mountinfo -exec grep -lsE "^[0-9]+ [0-9]+ $number " {} + 2> /dev/null |
    sed -n "s|^$root/proc/\([0-9][0-9]*\)/mountinfo$|\1|p" | sort -un
}

# Deepest first, so a mount inside another comes off before it.
targets=$(of_label | LC_ALL=C sort -r)
while IFS= read -r target; do
  [ -n "$target" ] || continue
  if ! umount "$target"; then
    users=""
    if [ -n "$prove" ]; then users=$(users_of "$target" | named); fi
    fail "couldn't unmount $target: ${users:-something} still uses it"
  fi
  changed=yes
done << TARGETS
$targets
TARGETS
listed
left=$(of_label)
if [ -n "$left" ]; then fail "$label is still mounted at $(printf '%s' "$left" | tr '\n' ' ')"; fi

# The kernel's own word: an exclusive open fails while the filesystem is mounted in any namespace, or anything else has
# claimed the disk.
if [ -n "$prove" ]; then
  udevadm settle || true # its own look at the disk after the unmount
  if ! python3 -c 'import os, sys; os.close(os.open(sys.argv[1], os.O_RDONLY | os.O_EXCL))' "$device" 2> /dev/null; then
    held=$(holders | named)
    if [ -n "$held" ]; then fail "$mount_point was unmounted, but it is still mounted for $held"; fi
    fail "$mount_point was unmounted, but something still has its disk, and it couldn't be found"
  fi
fi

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
