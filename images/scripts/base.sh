#!/bin/sh
# Base packages and settings that every VM gets (P0-IMAGE-LAYOUT, #12).
# Hardening is a separate, CIS-aligned role (P3-HARDEN); this file stays small.
set -eu
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get -y full-upgrade
apt-get -y install --no-install-recommends \
  cloud-init cloud-guest-utils open-vm-tools \
  sudo curl ca-certificates gnupg unattended-upgrades \
  minisign systemd-timesyncd
# curl and minisign are what first-boot agent enrollment needs (#14): they are in the image so
# first boot never depends on apt, which fails outright when the host's clock is wrong.
# systemd-timesyncd keeps the VM's clock on NTP after boot.
systemctl enable systemd-timesyncd

install -m 0644 /tmp/99-homelab.cfg /etc/cloud/cloud.cfg.d/99-homelab.cfg

# Key-only SSH from the start; the full SSH baseline comes with P3-HARDEN.
install -d -m 0755 /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-homelab.conf <<'CONF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
CONF

