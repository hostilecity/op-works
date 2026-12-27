#!/bin/sh
# Checks a VM cloned from the Packer template (FR-0.1, FR-0.2; AC-0.1, AC-0.2).
# Run on the VM as the admin user, through sudo:  sudo sh check-clone.sh [expected_root_gb]
# Prints one line per check and exits non-zero if any check fails.
set -u
want_gb="${1:-60}"
fail=0
ok()  { printf 'ok    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; fail=1; }

os="$(. /etc/os-release && echo "$ID")" # debian or ubuntu (ADR 0020)

# Disk: one partition, root is it, grown to about the disk size.
# Ubuntu's disk is GPT, which needs a small partition for GRUB beside it (its type is "BIOS boot").
parts=$(lsblk -nr -o TYPE /dev/sda | grep -c part)
bios=0
if [ "$os" = ubuntu ]; then bios=$(lsblk -nr -o PARTTYPE /dev/sda | grep -ci '^21686148-6449-6e6f-744e-656564454649$'); fi
[ "$((parts - bios))" -eq 1 ] && [ "$bios" -le 1 ] && ok "one partition on sda" || bad "expected one partition on sda, found $((parts - bios))"
swapparts=$(lsblk -nr -o FSTYPE /dev/sda | grep -c swap)
[ "$swapparts" -eq 0 ] && ok "no swap partition" || bad "swap partition present"
root_gb=$(df -BG --output=size / | tail -1 | tr -dc 0-9)
[ "$root_gb" -ge $((want_gb * 90 / 100)) ] && ok "root filesystem ${root_gb} GB (want about ${want_gb})" || bad "root filesystem only ${root_gb} GB (want about ${want_gb})"
swapon --show=NAME --noheadings | grep -q '^/swapfile$' && ok "swap file /swapfile active" || bad "no /swapfile in swapon"

# Network: the card gets its address over DHCP, set up where the distribution does it, with nothing that names the build VM's
# card (generalize.sh for Ubuntu, base.sh for Debian).
nic=$(ip -4 route show default | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -1)
if [ "$os" = ubuntu ]; then
  plans=$(ls /etc/netplan)
  [ "$plans" = 01-homelab.yaml ] && ok "netplan has the image's file only" || bad "netplan has: $(echo ${plans:-nothing})"
  grep -qi 'macaddress' /etc/netplan/*.yaml 2>/dev/null && bad "netplan names a card's MAC address" || ok "netplan names no MAC address"
  grep -qs '^[[:space:]]*iface[[:space:]]*en' /etc/network/interfaces && bad "/etc/network/interfaces sets up a card too" || ok "no card in /etc/network/interfaces"
else
  grep -qs "^[[:space:]]*iface[[:space:]]*${nic:-none}[[:space:]]*inet[[:space:]]*dhcp" /etc/network/interfaces && ok "${nic} is set up in /etc/network/interfaces" || bad "no DHCP for ${nic:-any card} in /etc/network/interfaces"
  [ -z "$(ls /etc/netplan 2>/dev/null)" ] && ok "no netplan file" || bad "netplan has files too"
fi

# Hostname resolves locally (cloud-init manage_etc_hosts).
getent hosts "$(hostname)" >/dev/null && ok "hostname $(hostname) resolves" || bad "hostname $(hostname) not in /etc/hosts"

# Identity: own machine-id and SSH host keys, no build user.
mid=$(cat /etc/machine-id 2>/dev/null)
[ -n "$mid" ] && ok "machine-id $mid (must differ between clones)" || bad "empty /etc/machine-id"
ls /etc/ssh/ssh_host_ed25519_key.pub >/dev/null 2>&1 && ok "SSH host keys generated" || bad "no SSH host keys"
id packer >/dev/null 2>&1 && bad "build user 'packer' still exists" || ok "no build user"
# The unit that removed it (generalize.sh) ran and turned itself off: one that failed would try again at each start.
unit=$(systemctl is-enabled remove-build-user.service 2>/dev/null)
[ "$unit" = disabled ] && ! systemctl is-failed --quiet remove-build-user.service && ok "the build user's removal is done" || bad "remove-build-user.service is ${unit:-not there}, or failed"
sshd -T 2>/dev/null | grep -qx 'passwordauthentication no' && ok "SSH passwords off" || bad "SSH password auth not off (run as root to check)"

# The admin user (whoever ran sudo) has passwordless sudo, which the console's worker needs for Ansible. Checked as
# that user: as root, sudo never asks.
admin="${SUDO_USER:-$(id -un)}"
if [ "$admin" = root ]; then
  printf 'skip  passwordless sudo: run through sudo as the admin user to check it\n'
elif runuser -u "$admin" -- sudo -n true 2>/dev/null; then
  ok "passwordless sudo for $admin"
else
  bad "sudo asks $admin for a password"
fi

# IPv6 is on: the build's ipv6.disable=1 was for the installer alone (generalize.sh).
grep -qw 'ipv6.disable=1' /proc/cmdline && bad "booted with ipv6.disable=1" || ok "IPv6 not disabled at boot"

# cloud-init finished without errors.
status=$(cloud-init status 2>/dev/null | sed -n 's/^status: //p')
[ "$status" = "done" ] && ok "cloud-init done" || bad "cloud-init status: ${status:-unknown}"

# guestinfo user data redacted after first boot (token not left readable).
if command -v vmware-rpctool >/dev/null; then
  ud=$(vmware-rpctool "info-get guestinfo.userdata" 2>/dev/null)
  case "$ud" in ""|"---") ok "guestinfo user data redacted" ;; *) bad "guestinfo user data still readable" ;; esac
fi

# The fleet agent isn't checked here: a VM gets it from the worker's Ansible run (FLEET-AGENT-SERVICE), whose
# fleet_agent role checks it runs and that no first-boot token file is left.

exit $fail
