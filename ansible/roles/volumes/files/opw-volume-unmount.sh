#!/bin/sh
# Before a volume's Delete is applied (VOLUME-DISKS, ADR 0017): opw-volume-unmount <name>. Unmounts /srv/<name> and drops
# its fstab line (LABEL=opw-<name>, as opw-volume writes it), so Terraform detaches a disk nothing uses. Exits non-zero,
# changing nothing more, when the unmount fails (something has files open on it): the worker then applies nothing.
# Prints "changed" when it changed anything. The same lock as opw-volume. OPW_VOLUME_ROOT prefixes the paths it reads
# and writes, for its tests (ansible/tests/test_opw_volume.py) only.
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
changed=""

mkdir -p "$root/run"
exec 9> "$root/run/opw-volume.lock"
flock 9

if findmnt -rn "$mount_point" > /dev/null; then
  umount "$mount_point" || fail "couldn't unmount $mount_point: something still uses it"
  changed=yes
fi

line="LABEL=$label $mount_point ext4 defaults,nofail 0 2"
if grep -qxF "$line" "$fstab"; then
  kept=$(grep -vxF "$line" "$fstab" || true)
  printf '%s\n' "$kept" > "$fstab.opw-new" || fail "couldn't write $fstab"
  mv "$fstab.opw-new" "$fstab" || fail "couldn't replace $fstab"
  changed=yes
fi
if grep -q "^LABEL=${label}[[:space:]]" "$fstab"; then
  fail "/etc/fstab mounts $label otherwise than opw-volume writes it: left alone"
fi

if [ -n "$changed" ]; then echo changed; fi
