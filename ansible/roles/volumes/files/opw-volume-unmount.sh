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
# a mount namespace of its own. So after it the mounts are listed again and the device is opened exclusively, which the
# kernel refuses while its filesystem is mounted in any namespace, or was unmounted lazily and is still in use, or while
# something has claimed the disk. Both are done again once the fstab line is gone, as systemd may mount it back in between.
# Who has it is named where that can be told. It doesn't show a process that has the disk itself open without claiming it.
#
# Before the unmount, the folder underneath, /srv/<name> on the system disk, is made unwritable (chattr +i), so nothing
# written there afterwards fills the system disk unseen; one that isn't empty stops it, still mounted. opw-volume opens the
# folder again once the volume is mounted there. A volume whose disk isn't there can't be proven: refused. --again: this
# change unmounted it before, so with folders to check it needn't be mounted.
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
untouched=": nothing was unmounted"
listed() {
  table=$(findmnt -rn -o TARGET,SOURCE) || fail "couldn't list the mounts$untouched"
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

# The folder underneath, through a mount of the system disk's /srv alone, where nothing is mounted over it. Made in a mount
# namespace of its own, which goes with its last process however that ends: this machine's mounts never have it, and
# nothing here is ever unmounted recursively.
if [ -n "$prove" ]; then
  command -v python3 > /dev/null 2>&1 || fail "python3 isn't installed, and without it whether anything still has $mount_point can't be told: left alone"
  below="$root/run/opw-volume.below"
  mkdir -p "$below" "$root/srv"
  looked=0
  # shellcheck disable=SC2016 # its own arguments
  unshare --mount --propagation private /bin/sh -c '
    mount --bind "$1" "$2" || exit 10
    mkdir -p "$2/$3" || exit 11
    found=$(ls -A "$2/$3") || exit 12
    [ -z "$found" ] || exit 13
    chattr +i "$2/$3" || exit 14
  ' sh "$root/srv" "$below" "$name" || looked=$?
  rmdir "$below" 2> /dev/null || true
  case $looked in
    0) ;;
    11) fail "couldn't make $mount_point on the system disk: left alone" ;;
    12) fail "couldn't read $mount_point on the system disk: left alone" ;;
    13) fail "$mount_point on the system disk, under the volume, isn't empty: left alone. Unmount the volume by hand, empty that folder, then mount it again" ;;
    14) fail "couldn't close $mount_point on the system disk: left alone" ;;
    *) fail "couldn't look under $mount_point: left alone" ;;
  esac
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
# The processes with a file or folder of the volume open, by its device, so also when it was unmounted lazily.
users() {
  timeout 60 python3 -c '
import os, sys
proc, device = sys.argv[1], os.stat(sys.argv[2]).st_rdev
for pid in sorted((p for p in os.listdir(proc) if p.isdigit()), key=int):
    places = [f"{proc}/{pid}/{name}" for name in ("cwd", "root", "exe")]
    try:
        places += [f"{proc}/{pid}/fd/{fd}" for fd in os.listdir(f"{proc}/{pid}/fd")]
    except OSError:
        pass
    for place in places:
        try:
            if os.stat(place).st_dev == device:
                print(pid)
                break
        except OSError:
            pass
' "$root/proc" "$device" 2> /dev/null || true
}
# What the kernel itself uses a file under a folder for: no process has it open.
kernel_users() {
  tail -n +2 "$root/proc/swaps" 2> /dev/null | while read -r file _rest; do
    case $file in "$1"/*) printf ', the swap file %s' "$file" ;; esac
  done
  losetup -ln -O NAME,BACK-FILE 2> /dev/null | while read -r loop file; do
    case $file in "$1"/*) printf ', the loop device %s on %s' "$loop" "$file" ;; esac
  done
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
    using=""
    if [ -n "$prove" ]; then
      using=$(users | named)
      using="${using:+, $using}$(kernel_users "$target")"
      using=${using#, }
    fi
    fail "couldn't unmount $target: ${using:-something} still uses it"
  fi
  changed=yes
  untouched=""
done << TARGETS
$targets
TARGETS
listed
left=$(of_label)
if [ -n "$left" ]; then fail "$label is still mounted at $(printf '%s' "$left" | tr '\n' ' ')"; fi

# The proof (--prove, above).
prove() {
  listed
  left=$(of_label)
  if [ -n "$left" ]; then fail "$label was unmounted, but it is mounted again at $(printf '%s' "$left" | tr '\n' ' ')"; fi
  udevadm settle || true # its own look at the disk after the unmount
  opened=0
  why=$(python3 -c '
import errno, os, sys
try:
    os.close(os.open(sys.argv[1], os.O_RDONLY | os.O_EXCL))
except OSError as error:
    print(error.strerror)
    sys.exit(16 if error.errno == errno.EBUSY else 1)
' "$device" 2>&1) || opened=$?
  [ "$opened" -ne 0 ] || return 0
  [ "$opened" -eq 16 ] || fail "$mount_point was unmounted, but whether anything still has it couldn't be told: $why"
  held=$(holders | named)
  if [ -n "$held" ]; then fail "$mount_point was unmounted, but it is still mounted for $held"; fi
  held=$(users | named)
  if [ -n "$held" ]; then fail "$mount_point was unmounted, but $held still has files open on it"; fi
  fail "$mount_point was unmounted, but something still has its disk, and it couldn't be found"
}
if [ -n "$prove" ]; then prove; fi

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
  if [ -n "$prove" ]; then prove; fi # a unit that needs the folder can have mounted it back, from the line that is gone now
fi

if [ -n "$changed" ]; then echo changed; fi
