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

try() { ansible-playbook -i localhost, -c local /images/harden.yml "$@" > /tmp/role.log 2>&1; }
role() { try "$@" || { cat /tmp/role.log; exit 1; }; }
# What it says when it must stop.
stops() {
  said=$1; shift
  if try "$@" || ! grep -qF "$said" /tmp/role.log; then cat /tmp/role.log; echo "It didn't stop with: $said"; exit 1; fi
}
# What the test boot's baseline gate (UBI-GATES) finds here, one a line.
baseline() {
  said=$(python3 -c 'import runpy, sys, yaml
check = runpy.run_path("/images/check-baseline.py")
print("\n".join(check["differences"](check["Machine"](), yaml.safe_load(open(sys.argv[1])))))' "/images/baselines/$1.yml")
  printf 'Baseline gate, %s:\n%s\n' "$1" "${said:-ok}"
}
installed() { dpkg-query -W -f='${db:Status-Status} ${Package}\n' "$@" 2> /dev/null | sed -n 's/^installed //p'; }
unwanted='snapd lxd-installer ufw multipath-tools open-iscsi apport landscape-common'
kept='apparmor chrony cloud-init curl minisign needrestart netplan.io openssh-server sudo ubuntu-pro-client unattended-upgrades'

# As Ubuntu's installer leaves a server: its metapackage and what comes with it, and every source it turns on.
if grep -q '^ID=ubuntu$' /etc/os-release; then
  sed -i -e 's/^Suites: resolute resolute-updates.*/& resolute-backports/' -e 's/^Components:.*/Components: main restricted universe multiverse/' /etc/apt/sources.list.d/ubuntu.sources
  # The container's own image turns updates by themselves off, which no installed system does.
  off=$(grep -rl 'APT::Periodic::Enable' /etc/apt/apt.conf.d || true)
  echo "Turned off by the container's image: ${off:-nothing}, of $(dpkg-query -S $off 2> /dev/null || echo no package)"
  # shellcheck disable=SC2086 # file names of apt's, without blanks
  rm -f $off
  apt-get update -qq
  # shellcheck disable=SC2086 # lists of names
  apt-get install -y -qq --no-install-recommends ubuntu-server $kept $unwanted > /dev/null
  # Harder than the installer: nothing but the role says that any of these is wanted for itself.
  # shellcheck disable=SC2086
  apt-mark auto $kept > /dev/null
  # In place of the real kernel, which a container has no use for.
  mkdir -p /tmp/kernel/DEBIAN
  printf 'Package: linux-generic\nVersion: 1\nArchitecture: all\nMaintainer: nobody <nobody@example.com>\nDescription: stand-in\n' > /tmp/kernel/DEBIAN/control
  dpkg-deb --build /tmp/kernel /tmp/kernel.deb > /dev/null
  # shellcheck disable=SC2086
  echo "Installed as by the installer: $(installed ubuntu-server $unwanted $kept | tr '\n' ' ')"
  baseline ubuntu2604
  for wrong in 'snapd installed' 'linux-generic not installed' "needrestart's mode is u, from its apt hook" 'source resolute multiverse from archive.ubuntu.com' 'source resolute-backports from archive.ubuntu.com'; do
    printf '%s\n' "$said" | grep -qxF "$wrong" || { echo "It didn't say: $wrong"; exit 1; }
  done
  stops 'would also remove ubuntu-server. Nothing was removed.' -e '{"harden_ubuntu_kept_packages": ["ubuntu-server"]}'
  [ -n "$(installed snapd)" ] || { echo "It removed something before it stopped."; exit 1; }
  stops 'with no -hwe- package: neither is installed'
  dpkg -i /tmp/kernel.deb > /dev/null
fi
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
baseline "$ID$(echo "$VERSION_ID" | tr -d .)"
if [ "$ID" = debian ]; then
  [ -z "$said" ] || exit 1
  echo 'deb http://deb.debian.org/debian sid main' > /etc/apt/sources.list.d/other.list
  baseline debian13
  [ "$said" = 'source sid from deb.debian.org' ] || exit 1
  exit 0
fi
apt-config dump | grep '^APT::Periodic' || true
# What is left is what a container hasn't: a first start, a running systemd, a swap file and AppArmor.
left=$(printf '%s\n' "$said" | grep -vE '^(no /var/lib/ubuntu-advantage/status\.json|apt-daily(-upgrade)?\.timer is enabled|swap on|/swapfile |AppArmor |apparmor\.service )' || true)
[ -z "$left" ] || { echo "The role leaves: $left"; exit 1; }

# What only Ubuntu has (tasks/ubuntu.yml), as fleet-security reads it.
is() { [ "$2" = "$3" ] || { printf '%s:\n%s\nwanted:\n%s\n' "$1" "$2" "$3"; exit 1; }; echo "$1: $(printf '%s' "$2" | tr '\n' ' ')"; }
role --check
is 'A dry run after it' "$(sed -n 's/.*\(changed=[0-9]*\).*\(failed=[0-9]*\).*/\1 \2/p' /tmp/role.log)" 'changed=0 failed=0'
is 'Sources' "$(apt-get indextargets --format '$(SITE) $(RELEASE) $(COMPONENT)' 'Created-By: Packages' | sort -u)" 'http://archive.ubuntu.com/ubuntu resolute main
http://archive.ubuntu.com/ubuntu resolute restricted
http://archive.ubuntu.com/ubuntu resolute universe
http://archive.ubuntu.com/ubuntu resolute-updates main
http://archive.ubuntu.com/ubuntu resolute-updates restricted
http://archive.ubuntu.com/ubuntu resolute-updates universe
http://security.ubuntu.com/ubuntu resolute-security main
http://security.ubuntu.com/ubuntu resolute-security restricted
http://security.ubuntu.com/ubuntu resolute-security universe'
is 'needrestart' "$(cat /etc/needrestart/needrestart.conf /etc/needrestart/conf.d/*.conf | grep '^ *\$nrconf{restart}')" "\$nrconf{restart} = 'l';"
is 'Release upgrades' "$(grep '^Prompt' /etc/update-manager/release-upgrades)" 'Prompt=never'
is 'News' "$(pro config show apt_news | tr -s ' ') $(grep ENABLED /etc/default/motd-news) $(systemctl is-enabled motd-news.timer)" 'apt_news False ENABLED=0 disabled'
# shellcheck disable=SC2086 # a list of names
is 'Left of what it purges' "$(dpkg-query -W -f='${db:Status-Status} ${Package}\n' $unwanted popularity-contest 2> /dev/null | grep -v '^not-installed' || true)$(ls -d /snap /var/snap /var/lib/snapd 2> /dev/null || true)" ''
# shellcheck disable=SC2086
is 'Kept' "$(installed $kept | sort | tr '\n' ' ' | sed 's/ $//')" "$kept"
is 'snapd that apt would install' "$(apt-cache policy snapd | sed -n 's/^ *Candidate: //p')" '(none)'
is 'cloud-init sets up the network for' "$(sed -n 's/^ *when: //p' /etc/cloud/cloud.cfg.d/98-homelab-hotplug.cfg)" '[boot-new-instance]'
is 'umask' "$(sed -n 's/^UMASK[[:space:]]*//p' /etc/login.defs)" '027'
is 'Password checks in PAM' "$(grep -c '^password.*pam_pwquality.so' /etc/pam.d/common-password)" 1
apt-get install -y -qq --no-install-recommends libpwquality-tools > /dev/null 2>&1
for password in 'aB3$efgh' 'abcdefghijklmnopqrst' 'aB3$eeeeWq7!zXv'; do
  if printf '%s\n' "$password" | pwscore > /dev/null 2>&1; then echo "The password checks let $password through."; exit 1; fi
done
printf '%s\n' 'vK7$mQz2!pLw9#Rt' | pwscore > /dev/null || { echo "The password checks refuse a good one."; exit 1; }
(umask 027; apt-get update -qq; apt-get install -y -qq --reinstall minisign > /dev/null) 2>&1 | grep -iE '^[WE]:' && { echo "apt fails with that umask."; exit 1; }
echo 'Password checks refuse a short, a plain and a repeating one. apt works with that umask.'
