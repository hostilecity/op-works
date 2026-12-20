#!/bin/sh
# Before a volume's Delete is applied (VOLUME-DISKS, ADR 0017): opw-volume-unmount <name>. Unmounts every mount of the
# volume's filesystem (LABEL=opw-<name>), at /srv/<name> or anywhere else, and drops its fstab line, as opw-volume
# writes it, so Terraform detaches a disk nothing uses. It refuses, changing nothing, when fstab mounts the label
# otherwise or /srv/<name> is mounted from anything else (a bind, NFS or another disk: left alone), and stops when an
# unmount fails (something has files open on it) or anything of the label is still mounted after: the worker then
# applies nothing. fstab keeps its mode, owner and SELinux context. Prints "changed" when it changed anything. The same
# lock as opw-volume. OPW_VOLUME_ROOT prefixes the paths it reads and writes, for its tests
# (ansible/tests/test_opw_volume.py) only.
set -eu

root=${OPW_VOLUME_ROOT:-}
name=$1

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
fstab="$root/etc/fstab"
line="LABEL=$label $mount_point ext4 defaults,nofail 0 2"
changed=""

mkdir -p "$root/run"
exec 9> "$root/run/opw-volume.lock"
flock 9

if grep "^LABEL=${label}[[:space:]]" "$fstab" | grep -qvxF "$line"; then
  fail "/etc/fstab mounts $label otherwise than opw-volume writes it: left alone"
fi

# The label's device, as the kernel names it (empty when no disk has the label), and each mount's target and source,
# a bind's source without its [/subfolder].
device=$(blkid -L "$label" 2> /dev/null || true)
if [ -n "$device" ]; then device=$(readlink -f "$device"); fi
mounts() {
  findmnt -rn -o TARGET,SOURCE | while read -r target source; do
    source=${source%%\[*}
    printf '%s %s\n' "$target" "$(readlink -f "$source" 2> /dev/null || printf '%s' "$source")"
  done
}
of_label() {
  [ -n "$device" ] || return 0
  mounts | while read -r target source; do
    if [ "$source" = "$device" ]; then printf '%s\n' "$target"; fi
  done
}

at_point=$(mounts | while read -r target source; do if [ "$target" = "$mount_point" ]; then printf '%s\n' "$source"; fi; done)
if [ -n "$at_point" ] && { [ -z "$device" ] || [ "$at_point" != "$device" ]; }; then
  fail "$mount_point is mounted from $at_point, not $label's disk: left alone"
fi

# Deepest first, so a mount inside another comes off before it.
for target in $(of_label | sort -r); do
  umount "$target" || fail "couldn't unmount $target: something still uses it"
  changed=yes
done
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
  changed=yes
fi

if [ -n "$changed" ]; then echo changed; fi
