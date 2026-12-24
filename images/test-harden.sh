#!/bin/sh
# The hardening role applied for real, twice, in a throwaway container (Infra CI, "Hardening role in containers"): it
# reaches its end, changes nothing the second time, and leaves only the distribution's security updates to install by
# themselves. Only there: it stops without the variable CI passes, and outside a container. What needs a running systemd,
# the test boot checks.
# shellcheck disable=SC2016 # ${distro_codename} is unattended-upgrades's own
set -eu
if [ "${HARDEN_TEST:-}" != 1 ] || [ ! -e /.dockerenv ]; then
  echo "Only in a container of CI's own, thrown away after: it changes the system it runs on." >&2
  exit 2
fi

export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 ANSIBLE_CONFIG=/images/ansible.cfg
export SYSTEMD_OFFLINE=1 # units are enabled, and none is started
apt-get update -qq
# What base.sh and the installer have put on a real build VM, and Ansible itself.
apt-get install -y -qq --no-install-recommends ansible-core python3-apt openssh-server sudo systemd unattended-upgrades > /dev/null
mkdir -p /run/sshd

# Where Ubuntu's own settings let updates come from, which vars/Ubuntu.yml follows but for Pro's.
if grep -q '^ID=ubuntu$' /etc/os-release; then
  shipped=$(sed -n 's/^[[:space:]]*"\(${distro_id}:.*\)";$/\1/p' /etc/apt/apt.conf.d/50unattended-upgrades)
  [ "$shipped" = '${distro_id}:${distro_codename}
${distro_id}:${distro_codename}-security' ] || { echo "Ubuntu's own origins are now: $shipped"; exit 1; }
fi

role() { ansible-playbook -i localhost, -c local /images/harden.yml > /tmp/role.log 2>&1 || { cat /tmp/role.log; exit 1; }; }
role
tail -n 3 /tmp/role.log
role
grep -q ' changed=0 ' /tmp/role.log || { cat /tmp/role.log; echo "The second run changed something."; exit 1; }

# shellcheck source=/dev/null
. /etc/os-release
case $ID in
  debian) want="origin=Debian,codename=\${distro_codename}-security,label=Debian-Security" ;;
  ubuntu) want="origin=Ubuntu,archive=\${distro_codename}-security,label=Ubuntu
origin=Ubuntu,archive=\${distro_codename},label=Ubuntu" ;;
esac
got=$(apt-config dump | sed -n 's/^Unattended-Upgrade::\(Origins-Pattern\|Allowed-Origins\):: "\(.*\)";$/\2/p')
[ "$got" = "$want" ] || { echo "Updates would come from: $got"; exit 1; }
echo "$PRETTY_NAME: applied, unchanged the second time, updates from $got"
