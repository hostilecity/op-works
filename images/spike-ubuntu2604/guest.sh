#!/bin/sh
# What UBI-SPIKE reads inside a VM, as root. spike.py and its Packer template run it; never by hand on a real VM.
#   guest.sh findings   on the build VM, before anything is changed   -> /run/spike/findings.txt
#   guest.sh scripts    runs base.sh and generalize.sh as they are, and records what they did   -> /run/spike/scripts.txt
#   guest.sh base, then guest.sh generalize   the same in two, so that the hardening role can run between them as in the image's build
#   guest.sh clone      on the clone, to standard output
#   guest.sh hardened   on the clone after the hardening role, to standard output: what findings read before it, again
# "fact <name>: <value>" lines answer a question; "### <name>" starts raw output. No command's failure stops it.
# shellcheck disable=SC2012,SC2013,SC2016 # file and server names here have no spaces; $nrconf is needrestart's own
set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
DIR=/run/spike

fact() { printf 'fact %s: %s\n' "$1" "$(printf '%s' "${2:-none}" | tr '\n' ' ' | sed 's/  */ /g; s/ $//')"; }
raw() { printf '### %s\n' "$1"; shift; "$@" 2>&1 < /dev/null || true; }
yes_no() { if "$@" > /dev/null 2>&1; then echo yes; else echo no; fi; }
installed() { dpkg-query -W -f='${db:Status-Status} ${Package} ${Version}\n' "$@" 2> /dev/null | awk '$1 == "installed" { print $2, $3 }'; }
# So that two machines' IDs can be compared without showing either.
mark() { if [ -s "$1" ]; then sha256sum < "$1" | cut -c1-8; else echo empty; fi; }
files() { for file in "$@"; do [ ! -f "$file" ] || { echo "== $file"; cat "$file"; }; done; }

# What the installer, or a build, leaves that a clone must not have.
leftovers() {
  fact "$1-cloud-files" "$(ls /etc/cloud/cloud.cfg.d /etc/cloud/clean.d 2> /dev/null | tr '\n' ' ')"
  fact "$1-netplan-files" "$(ls /etc/netplan 2> /dev/null)"
  fact "$1-netplan-has-mac" "$(yes_no grep -rqi macaddress /etc/netplan)"
  fact "$1-hostname" "$(cat /etc/hostname 2> /dev/null)"
  fact "$1-machine-id" "$(mark /etc/machine-id)"
  fact "$1-host-key" "$(mark /etc/ssh/ssh_host_ed25519_key.pub)"
  fact "$1-swap-img" "$(yes_no test -e /swap.img)"
  raw "$1 cloud-init files" files /etc/cloud/cloud.cfg.d/* /etc/cloud/clean.d/* /etc/cloud/ds-identify.cfg
  raw "$1 netplan" files /etc/netplan/*
  raw "$1 var-lib-cloud" ls -la /var/lib/cloud
}

# What UBI-HARDEN wants gone, what goes with it, and whether that is something the image needs. Simulated only.
UNWANTED="snapd lxd-installer ufw multipath-tools open-iscsi apport popularity-contest landscape-common"
NEEDED="openssh-server cloud-init cloud-guest-utils open-vm-tools chrony netplan.io nftables unattended-upgrades needrestart ubuntu-pro-client linux-generic minisign apparmor sudo"
purge_list() {
  # shellcheck disable=SC2086 # lists of names
  present=$(installed $UNWANTED | awk '{ print $1 }' | tr '\n' ' ')
  fact purge-installed "$present"
  # shellcheck disable=SC2086
  apt-get -s --autoremove purge $present > "$DIR/purge.txt" 2>&1
  gone=$(sed -n 's/^Purg \([^ ]*\) .*/\1/p' "$DIR/purge.txt" | sort -u)
  fact purge-removes "$gone"
  taken=
  for package in $NEEDED; do if printf '%s\n' "$gone" | grep -qx "$package"; then taken="$taken $package"; fi; done
  fact purge-takes-needed "$taken"
}

needrestart_mode() {
  echo "set to: $(cat /etc/needrestart/needrestart.conf /etc/needrestart/conf.d/*.conf 2> /dev/null | sed -n 's/^ *\$nrconf{restart} *= *\(.*\);.*/\1/p' | tail -n 1); apt's hook: $(grep -ho 'needrestart.*' /etc/apt/apt.conf.d/*needrestart* 2> /dev/null | tr '\n' ' ')"
}

names() { installed | awk '{ print $1 }' | sort -u; }

component() { apt-cache policy "$1" 2> /dev/null | sed -n 's#^ *[0-9]* [^ ]* [^/ ]*/\([a-z]*\) amd64 Packages$#\1#p' | sort -u; }

findings() {
  # Nothing else may take apt's lock while this reads and base.sh installs.
  systemctl stop apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service unattended-upgrades.service > /dev/null 2>&1

  fact build-cloud-init "$(cloud-init status 2>&1 | head -n 1), when Packer can first sign in"
  fact os "$(sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' /etc/os-release)"
  fact boot-line-semicolon "$(if grep -q 'spike=a;b' /var/log/spike-live.txt; then echo "kept, with single quotes in GRUB's console"; else echo 'lost'; fi)"
  fact live-ssh "$(sed '1d; /^tools:/d' /var/log/spike-live.txt 2> /dev/null | tr '\n' ' ') (ssh.socket, ssh.service, before early-commands stopped them)"
  fact live-vmware-tools "$(sed -n 's/^tools: //p' /var/log/spike-live.txt)"
  raw "live session" cat /var/log/spike-live.txt

  fact kernel-running "$(uname -r)"
  fact kernel-packages "$(installed 'linux-generic*' 'linux-virtual*' 'linux-image-generic*' 'linux-image-virtual*')"
  fact kernel-hwe "$(yes_no sh -c "dpkg-query -W -f='\${db:Status-Status} \${Package}\n' 'linux-*' | grep '^installed .*hwe'")"
  raw "kernel packages" installed 'linux-*'

  fact root-partition "$(findmnt -n -o SOURCE,FSTYPE /)"
  raw disk lsblk -o NAME,SIZE,TYPE,FSTYPE,PARTTYPENAME,MOUNTPOINTS
  fact active-swap "$(swapon --show=NAME --noheadings)"
  leftovers build
  raw "release-upgrades" cat /etc/update-manager/release-upgrades

  fact apt-update "$(if apt-get -o Acquire::ForceIPv4=true update > "$DIR/apt.txt" 2>&1; then echo works; else echo failed; fi)"
  raw "apt update" tail -n 5 "$DIR/apt.txt"
  raw "apt sources" files /etc/apt/sources.list /etc/apt/sources.list.d/*
  fact apt-suites "$(sed -n 's/^Suites: *//p' /etc/apt/sources.list.d/*.sources | tr ' ' '\n' | sort -u)"
  fact apt-components "$(sed -n 's/^Components: *//p' /etc/apt/sources.list.d/*.sources | tr ' ' '\n' | sort -u)"
  for package in minisign age jq; do fact "component-$package" "$(component "$package")"; done
  raw "minisign, age and jq" apt-cache policy minisign age jq

  fact pro-package "$(installed ubuntu-pro-client ubuntu-advantage-tools)"
  fact pro-attached "$(pro status --format json 2> /dev/null | sed -n 's/.*"attached": *\([a-z]*\).*/\1/p' | head -n 1)"
  fact pro-status-file "$(ls /var/lib/ubuntu-advantage/status.json /var/lib/ubuntu-pro/status.json 2> /dev/null)"
  fact pro-apt-news "$(pro config show apt_news 2> /dev/null)"
  fact motd-news "$(sed -n 's/^ENABLED=//p' /etc/default/motd-news 2> /dev/null)"
  raw "Pro" ls -la /var/lib/ubuntu-advantage /var/lib/ubuntu-pro /etc/ubuntu-advantage
  raw "motd" ls /etc/update-motd.d

  fact needrestart "$(installed needrestart)"
  raw "needrestart" ls -laR /etc/needrestart
  fact needrestart-mode "$(needrestart_mode)"

  purge_list
  raw "purge, simulated" cat "$DIR/purge.txt"
  fact apparmor "enabled: $(aa-enabled 2>&1), apparmor.service $(systemctl is-active apparmor)"
  fact login-umask "$(sed -n 's/^UMASK[[:space:]]*//p' /etc/login.defs)"
  fact pwquality "$(installed libpam-pwquality)"
  fact rpctool "$(command -v vmware-rpctool), of $(dpkg -S "$(readlink -f "$(command -v vmware-rpctool)")" 2> /dev/null | cut -d: -f1)"
  raw "listening" ss -tulnH

  fact time-service "chrony $(systemctl is-active chrony 2> /dev/null), systemd-timesyncd $(systemctl is-active systemd-timesyncd 2> /dev/null)"
  fact chrony "$(installed chrony)"
  fact time-servers "$(cat /etc/chrony/chrony.conf /etc/chrony/conf.d/* /etc/chrony/sources.d/* 2> /dev/null | sed -n 's/^ *\(pool\|server\) *\([^ ]*\).*/\2/p' | sort -u)"
  nts=
  for server in $(cat /etc/chrony/chrony.conf /etc/chrony/conf.d/* /etc/chrony/sources.d/* 2> /dev/null | sed -n 's/^ *\(pool\|server\) *\([^ ]*\) .*nts.*/\2/p' | sort -u); do
    if timeout 8 bash -c "exec 3<> /dev/tcp/$server/4460" 2> /dev/null; then nts="$nts $server ok;"; else nts="$nts $server no answer;"; fi
  done
  fact nts-port-4460 "$nts"
  fact chrony-synced "$(chronyc tracking 2> /dev/null | sed -n 's/^Leap status *: *//p')"
  raw "chrony files" files /etc/chrony/chrony.conf /etc/chrony/conf.d/* /etc/chrony/sources.d/*
  raw "chrony sources" chronyc -N sources
  raw "chrony authdata" chronyc -N authdata

  fact snaps "$(snap list 2> /dev/null | awk 'NR > 1 { print $1 }')"
  raw "snaps" snap list

  fact sudo "$(readlink -f "$(command -v sudo)"), $(sudo --version 2>&1 | head -n 1)"
  fact coreutils "$(readlink -f "$(command -v ls)"), $(ls --version 2>&1 | head -n 1)"
  fact visudo "$(readlink -f "$(command -v visudo)")"
  raw "tools" installed 'sudo*' 'coreutils*' 'rust-coreutils*' openssh-server cloud-init cloud-guest-utils open-vm-tools
  raw "failed units" systemctl --failed --no-pager --plain
}

# login <password file>: whether the build user can sign in over SSH with the password.
login() {
  # Not in /run, which is mounted noexec.
  ask=$(mktemp /root/spike-ask.XXXXXX)
  printf '#!/bin/sh\nexec cat %s\n' "$1" > "$ask"
  chmod 0700 "$ask"
  DISPLAY=:0 SSH_ASKPASS="$ask" SSH_ASKPASS_REQUIRE=force timeout 30 ssh -F none -o PreferredAuthentications=password -o PubkeyAuthentication=no \
    -o NumberOfPasswordPrompts=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null packer@127.0.0.1 true < /dev/null > /dev/null 2>&1
  result=$?
  rm -f "$ask"
  return "$result"
}

# script <name>: runs it as Packer does; if a command stops it, once more past every failure, so the rest is seen too.
script() {
  raw "$1" true
  if sh -eux "$DIR/$1" > "$DIR/$1.log" 2>&1 < /dev/null; then
    fact "$1" "ran to its end"
  else
    fact "$1" "stopped, at: $(grep '^+' "$DIR/$1.log" | tail -n 1)"
    tail -n 25 "$DIR/$1.log"
    sed 's/^set -eu$/set -u/' "$DIR/$1" > "$DIR/$1.again"
    sh -ux "$DIR/$1.again" > "$DIR/$1.log" 2>&1 < /dev/null
  fi
  grep -iE '(warn|error|invalid|unrecognized|unexpected|not found|No such file|cannot|failed)' "$DIR/$1.log" | grep -v '^+' | sort -u | head -n 30
}

base() {
  password=$DIR/build-password
  # 2a: bcrypt, as Packer's bcrypt() makes it. 6: SHA-512 crypt, as the console's worker makes it.
  form=$(getent shadow packer | cut -d: -f2 | cut -d'$' -f2)
  if login "$password"; then
    fact password-hash "$(case $form in 2?) echo "bcrypt (\$$form\$), as Packer makes it," ;; 6) echo "SHA-512 crypt (\$6\$), as the console's worker makes it," ;; *) echo "form $form" ;; esac) lets the user in"
  else
    usermod -p "$(openssl passwd -6 -stdin < "$password")" packer
    if login "$password"; then fact password-hash "form $form refused, SHA-512 crypt works"; else fact password-hash "neither form $form nor SHA-512 crypt let the user in"; fi
  fi
  rm -f "$password"

  names > "$DIR/before.txt"
  script base.sh
  names > "$DIR/base.txt"
  fact base-removed "$(comm -23 "$DIR/before.txt" "$DIR/base.txt")"
  fact time-after-base "chrony $(systemctl is-active chrony 2> /dev/null), systemd-timesyncd $(systemctl is-active systemd-timesyncd 2> /dev/null)"
  fact disk-used-after-base "$(df -BM --output=used / | tail -n 1)"
}

generalize() {
  names > "$DIR/base.txt" # again: the hardening role may have run since
  script generalize.sh
  names > "$DIR/generalize.txt"
  fact generalize-removed "$(comm -23 "$DIR/base.txt" "$DIR/generalize.txt")"
  leftovers image

  fact network-after-generalize "$(if grep -rq dhcp4 /etc/netplan 2> /dev/null; then echo 'set up by generalize.sh'; else echo 'none: a clone gets no address'; fi)"
  raw "netplan check" netplan generate
  fact kernel-after-base "$(installed 'linux-image-[0-9]*')"
  rm -f /var/log/spike-live.txt
  sync
}

clone() {
  fact clone-kernel "$(uname -r)"
  fact clone-interface "$(ip -4 -o route show default | sed -n 's/.* dev \([^ ]*\).*/\1/p')"
  fact clone-boot "$(if cloud-init status --wait > /dev/null 2>&1; then echo 'cloud-init ended well'; else echo "cloud-init status exits $?"; fi)"
  fact clone-datasource "$(cloud-id 2> /dev/null)"
  fact clone-cloud-init "$(cloud-init status --long 2> /dev/null | sed -n 's/^\(status\|extended_status\): *//p')"
  raw "clone cloud-init status" cloud-init status --long
  raw "clone cloud-init warnings" grep -hE 'WARNING|ERROR' /var/log/cloud-init.log
  fact clone-root "$(df -BG --output=size / | tail -n 1) of a $(lsblk -dn -o SIZE /dev/sda) disk"
  raw "clone disk" lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS
  leftovers clone
  fact clone-build-user "$(if id packer > /dev/null 2>&1; then echo 'still there'; else echo removed; fi)"
  raw "clone build user" systemctl status --no-pager remove-build-user.service
  fact clone-ssh-passwords "$(sshd -T 2> /dev/null | sed -n 's/^passwordauthentication //p')"
  fact clone-swap "$(swapon --show=NAME --noheadings)"
  fact clone-time "synchronized: $(timedatectl show -p NTPSynchronized --value), chrony $(systemctl is-active chrony 2> /dev/null), systemd-timesyncd $(systemctl is-active systemd-timesyncd 2> /dev/null)"
  raw "clone network" networkctl --no-pager list
  raw "clone failed units" systemctl --failed --no-pager --plain
  raw "clone slow units" sh -c 'systemd-analyze; systemd-analyze blame --no-pager | head -n 8'
}

hardened() {
  fact hardened-sources "$(sed -n 's/^\(Suites\|Components\): *//p' /etc/apt/sources.list.d/*.sources | tr ' ' '\n' | sort -u)"
  fact hardened-prompt "$(sed -n 's/^Prompt=//p' /etc/update-manager/release-upgrades)"
  # shellcheck disable=SC2086 # a list of names
  fact hardened-unwanted "$(installed $UNWANTED | awk '{ print $1 }')"
  fact hardened-snaps "$(snap list 2> /dev/null | awk 'NR > 1 { print $1 }')"
  fact hardened-needrestart "$(needrestart_mode)"
  fact hardened-news "$(pro config show apt_news 2> /dev/null), motd-news $(sed -n 's/^ENABLED=//p' /etc/default/motd-news 2> /dev/null)"
  fact hardened-umask "$(sed -n 's/^UMASK[[:space:]]*//p' /etc/login.defs), in this session $(umask)"
  fact hardened-pwquality "$(installed libpam-pwquality), $(sed -n 's/^\([a-z]* = -*[0-9]*\)$/\1,/p' /etc/security/pwquality.conf.d/*.conf | tr '\n' ' ') $(grep -c '^password.*pam_pwquality.so' /etc/pam.d/common-password) line in common-password"
  # shellcheck disable=SC2086 # a list of names
  fact hardened-kept "$(installed $NEEDED | awk '{ print $1 }')"
  fact hardened-time "chrony $(systemctl is-active chrony 2> /dev/null), systemd-timesyncd $(systemctl is-active systemd-timesyncd 2> /dev/null)"
}

# Docker Hub refuses GitHub's runners at times. Before Docker is installed: it reads this at its first start.
mirror() {
  mkdir -p /etc/docker
  echo '{"registry-mirrors": ["https://mirror.gcr.io"]}' > /etc/docker/daemon.json
}

postgres() { docker exec postgres psql -U postgres -Atc 'select version()' -c 'select datname from pg_database' 2>&1; }

# Once the console's own playbook has installed them (UBI-ROLES).
services() {
  fact services-docker "$(sed -n 's/^\(URIs\|Suites\): *//p' /etc/apt/sources.list.d/docker.sources | tr '\n' ' '), $(systemctl is-active docker), waits for the network: $(systemctl is-enabled systemd-networkd-wait-online.service)"
  fact services-postgres "$(postgres)"
  fact services-backup "timer $(systemctl is-active op-works-backup.timer), age $(age --version), $(jq --version)"
}

# open-vm-tools has no host here to talk to.
services_restarted() {
  for _ in $(seq 24); do if postgres | grep -q '^PostgreSQL'; then break; fi; sleep 5; done
  fact services-after-restart "$(postgres), failed units: $(systemctl --failed --no-legend --plain | cut -d' ' -f1 | grep -v '^open-vm-tools' || echo none)"
}

case ${1:-} in
  findings) findings > "$DIR/findings.txt" 2>&1; chmod 0644 "$DIR/findings.txt" ;;
  scripts) { base; generalize; } > "$DIR/scripts.txt" 2>&1; chmod 0644 "$DIR/scripts.txt" ;;
  base) base > "$DIR/scripts.txt" 2>&1; chmod 0644 "$DIR/scripts.txt" ;;
  generalize) generalize >> "$DIR/scripts.txt" 2>&1 ;;
  clone) clone ;;
  hardened) hardened ;;
  mirror) mirror ;;
  services) services ;;
  services_restarted) services_restarted ;;
  *) echo "Usage: guest.sh findings|scripts|base|generalize|clone|hardened|mirror|services|services_restarted" >&2; exit 2 ;;
esac
