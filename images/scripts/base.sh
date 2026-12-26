#!/bin/sh
# Base packages and settings that every VM gets (P0-IMAGE-LAYOUT, #12).
# Hardening is a separate, CIS-aligned role (P3-HARDEN); this file stays small.
set -eu
export DEBIAN_FRONTEND=noninteractive
os="$(. /etc/os-release && echo "$ID")" # debian or ubuntu (ADR 0020)
# What keeps the clock right: systemd-timesyncd on Debian. Ubuntu's own is chrony, over NTS, which it would replace.
clock=systemd-timesyncd
[ "$os" != ubuntu ] || clock=chrony

# apt over IPv4 for the rest of the build (this script and the hardening role): Protected Network hands out IPv6
# addresses with no route out, and apt tries IPv6 first (owner, 2026-12-11). generalize.sh removes it.
echo 'Acquire::ForceIPv4 "true";' > /etc/apt/apt.conf.d/99-build-ipv4

apt-get update
apt-get -y full-upgrade
apt-get -y install --no-install-recommends \
  cloud-init cloud-guest-utils open-vm-tools \
  sudo curl ca-certificates gnupg unattended-upgrades \
  minisign "$clock"
# curl and minisign are what the fleet agent's install needs (the fleet_agent role, FLEET-AGENT-SERVICE) and the
# image test boot's release check: in the image, so neither depends on apt, which fails when the clock is wrong.
systemctl enable "$clock"

install -m 0644 /tmp/99-homelab.cfg /etc/cloud/cloud.cfg.d/99-homelab.cfg
if [ "$os" = ubuntu ]; then
  # Without this a clone's first boot writes Ubuntu's default apt sources over the image's (fleet-cmdb B3). User data
  # with an apt: block of its own must say it again, as that block replaces this one.
  cat > /etc/cloud/cloud.cfg.d/90-apt-sources.cfg <<'CONF'
apt:
  preserve_sources_list: true
CONF
fi

# Boot waits for the network card's DHCP lease (MOVE-RESTARTS-SERVICES): the installer's "allow-hotplug <nic>" becomes
# "auto <nic>" for each card with an "iface <nic> inet dhcp" stanza (never lo), which ifupdown-wait-online.service
# waits for, so network-online.target, and Docker after it, come once the VM has its lease and nameservers. The docker
# role makes the same change on existing VMs (tests/test_services_restart.py checks both on one sample file).
# begin: auto DHCP cards
interfaces=/etc/network/interfaces
if [ -f "$interfaces" ]; then
  awk '$1 == "iface" && $3 == "inet" && $4 == "dhcp" && $2 != "lo" { print $2 }' "$interfaces" | sort -u | while read -r nic; do
    escaped=$(printf '%s' "$nic" | sed 's/[.[\*^$/]/\\&/g')
    sed -i -E "s/^allow-hotplug[[:space:]]+${escaped}[[:space:]]*\$/auto ${nic}/" "$interfaces"
  done
fi
# end: auto DHCP cards
if systemctl list-unit-files --no-legend --plain ifupdown-wait-online.service | grep -q ifupdown-wait-online; then
  systemctl enable ifupdown-wait-online.service
fi

# Passwordless sudo for the build user while the hardening role runs (P3-HARDEN); generalize.sh removes it.
install -d -m 0755 /etc/sudoers.d
echo 'packer ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/90-packer-build
chmod 0440 /etc/sudoers.d/90-packer-build
visudo -cf /etc/sudoers.d/90-packer-build

# Key-only SSH from the start; the full SSH baseline is the hardening role's (roles/harden).
install -d -m 0755 /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-homelab.conf <<'CONF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
CONF

