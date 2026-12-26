#!/bin/sh
# Ubuntu's build VM alone (UBI-TEMPLATE): until the first boot has ended, so that base.sh doesn't share apt with it or
# change files that cloud-init still writes. Packer can sign in long before.
#
# cloud-init's own status isn't enough. Near the end of the first boot the installer's settings write /etc/cloud/cloud-init.disabled
# and from then on `cloud-init status --wait` says "disabled" and returns at once, whether or not the final stage still runs.
# result.json is what that stage writes at its end.
set -eu
cloud-init status --wait || true
tries=0
until [ -s /run/cloud-init/result.json ]; do
  tries=$((tries + 1))
  if [ "$tries" -gt 300 ]; then
    echo "The first boot didn't end within 10 minutes. cloud-init says:" >&2
    cloud-init status --long >&2 || true
    exit 1
  fi
  sleep 2
done
# And nothing that runs by itself may take apt's lock from here on. They start again on each clone.
systemctl stop apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service unattended-upgrades.service
