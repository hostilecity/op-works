#!/bin/sh
# What spike.sh runs on the throwaway VM, as root over SSH: ssh ... sudo sh -s -- <what> < guest.sh
# It refuses any machine that isn't the spike's.
set -eu
case $(hostname) in
  spike-old | spike-new) ;;
  *) echo "this isn't the spike's VM: $(hostname)" >&2; exit 3 ;;
esac

case $1 in
  # The volume is mounted: leave something on it.
  proof)
    findmnt -rn /srv/data > /dev/null
    echo kept > /srv/data/proof
    sync
    ;;
  # The hostname, as the console's play would change it, and kept through cloud-init's next boots.
  hostname)
    hostnamectl set-hostname spike-new
    sed -i 's/spike-old/spike-new/g' /etc/hosts
    python3 - <<'PY'
import yaml
skip = {"update_hostname", "update_etc_hosts"}
modules = yaml.safe_load(open("/etc/cloud/cloud.cfg"))["cloud_init_modules"]
kept = [m for m in modules if (m[0] if isinstance(m, list) else m) not in skip]
with open("/etc/cloud/cloud.cfg.d/99-spike-hostname.cfg", "w") as f:
    yaml.safe_dump({"preserve_hostname": True, "cloud_init_modules": kept}, f)
PY
    ;;
  # One fact per line, as <what>=<value>.
  facts)
    echo "hostname=$(hostname)"
    echo "hosts=$(getent hosts "$(hostname)" | tr -s ' ' || true)"
    echo "old name in /etc/hosts=$(grep -c spike-old /etc/hosts || true)"
    echo "sudo warning=$(sudo true 2>&1 | head -n 1)"
    echo "host keys=$(cat /etc/ssh/ssh_host_*_key.pub | sha256sum | cut -c1-16)"
    echo "cloud-init=$(cloud-init status --long 2>&1 | sed -n 's/^extended_status: //p')"
    echo "volume=$(cat /srv/data/proof 2> /dev/null || echo 'not there')"
    echo "disks=$(lsblk -dno TYPE | grep -c disk || true)"
    ;;
  # In two seconds, so this SSH call ends well first.
  reboot) systemd-run --quiet --on-active=2 --timer-property=AccuracySec=100ms systemctl reboot ;;
  boot) cat /proc/sys/kernel/random/boot_id ;;
  disks) lsblk -dno TYPE | grep -c disk || true ;;
  # Before a delete, as the worker does.
  unmount)
    if findmnt -rn /srv/data > /dev/null; then umount /srv/data; fi
    sed -i '/[[:space:]]\/srv\/data[[:space:]]/d' /etc/fstab
    systemctl daemon-reload
    ;;
  # The detach steps' two volumes: something different on each, then what each has now, as <name>=<label> <what is on it>.
  proofs)
    for name in data keep; do
      findmnt -rn "/srv/$name" > /dev/null
      echo "kept-$name" > "/srv/$name/proof"
    done
    sync
    ;;
  volumes)
    for name in data keep; do
      echo "$name=$(findmnt -rno LABEL "/srv/$name" || echo 'not mounted') $(cat "/srv/$name/proof" 2> /dev/null || echo 'no proof')"
    done
    echo "fstab=$(grep -c '^LABEL=opw-data ' /etc/fstab || true)"
    ;;
  # Something that uses the volume, so an unmount fails; and its end.
  busy)
    # One an earlier try left would refuse the new one its name.
    systemctl stop spike-busy 2> /dev/null || true
    systemd-run --quiet --unit=spike-busy --working-directory=/srv/data sleep 900
    sleep 1
    ;;
  idle) systemctl stop spike-busy ;;
  *) echo "guest.sh: $1?" >&2; exit 2 ;;
esac
