# harden: the image's CIS-aligned hardening

The weekly image runs this role during its build (P3-BUILD), through Packer's Ansible provisioner (`images/harden.yml`). It covers FR-3.4's starting set. Every VM made from the image has it from its first boot.

**Wording (fleet-cmdb ADR 0010).** The role is *CIS-aligned*, never "compliant". It is written in the owner's own words. No CIS benchmark text is copied into it, its comments or this file. The CIS Debian Linux Benchmark and the CIS Ubuntu Linux 26.04 LTS Benchmark v1.0.0 are cited only to say which area a task belongs to. Section numbers can be added beside those areas when they are checked against the licensed edition in use. They are references only.

| What | Task file | Benchmark area (reference only) |
|---|---|---|
| A minimal package set: old clear-text clients and servers, discovery and printing removed if present, then what nothing depends on | `tasks/packages.yml` | Services; Service Clients |
| Key-only SSH, no root login, no empty passwords or host-based trust, fewer tries, idle sessions dropped, verbose sign-in logs | `tasks/ssh.yml` | Configure SSH Server |
| Security updates from the distribution's security archive installed daily, with no automatic reboot | `tasks/updates.yml` | Configure Software Updates |
| A default-deny firewall (nftables): inbound only SSH, loopback, replies, DHCPv6 replies and the ICMP each protocol needs, plus what a service declares in `/etc/nftables.d/*.nft`. Forwarded traffic is left to Docker. | `tasks/firewall.yml` | Host Based Firewall |
| Passwordless sudo for the admin user cloud-init creates (`harden_admin_user`, from Packer's `admin_user`), as which the console's worker runs Ansible. Its account has no password and SSH takes keys only. | `tasks/sudo.yml` | Configure Privilege Escalation: a deliberate departure. This user's sudo asks for no password, because its account has none and SSH takes keys only (owner, 2026-12-11) |
| auditd, recording changes to accounts, sudo and SSH settings, the clock, sign-ins, kernel modules and the firewall | `tasks/auditd.yml` | Configure System Accounting |

**Debian and Ubuntu.** The tasks above are shared. What differs in them is in `vars/Debian.yml` and `vars/Ubuntu.yml`, chosen by the distribution; any other stops the role. On Ubuntu, unattended upgrades take the release pocket beside the security one, as Ubuntu's own settings do: a security update may need a new dependency from it, and it doesn't change after the release (owner, 2026-12-25).

**On Ubuntu only,** `tasks/ubuntu.yml` sets what fleet-security's baseline asks of an op-works image (its `docs/operations/ubuntu-image.md`, B1 to B10). The section numbers are the ones that fleet-security's own checks cite:

| What | Baseline | CIS Ubuntu 26.04 LTS v1.0.0 (reference only) |
|---|---|---|
| Packages from Ubuntu's archive only: `resolute`, `-updates` and `-security`, with `main`, `restricted` and `universe` | B3 | |
| needrestart lists what to restart, and restarts nothing | B6 | |
| No release upgrades (`Prompt=never`) | B1 | |
| The Pro client stays, not attached. Its news in apt and the news at sign-in are off | B4 | |
| Purged: snapd and its snaps, `lxd-installer`, `ufw`, `multipath-tools`, `open-iscsi`, `apport`, `popularity-contest`, `landscape-common`. snapd can't come back with another package | B7 | |
| Checked, and the role stops if it isn't so: the kernel comes from `linux-generic`, with no `-hwe-` package, and AppArmor is on | B2, B8 | 1.3.1.2 |
| `UMASK 027`: new files aren't for others to read. It holds for people's sessions and for what they run with sudo | | 5.4.3.3 |
| `libpam-pwquality`: a new password has 14 characters or more, of all four kinds, and none more than three times in a row | | 5.3.3.2.2 to 5.3.3.2.4 |

- **cloud-init leaves the network alone after the first boot.** Otherwise it takes a card that is announced late in a start for a new one, and sets it up with another DHCP client ID, so the VM can come back with another address.
- **What the image needs stays.** Purging takes the `ubuntu-server` metapackages away. So the role first marks cloud-init, chrony, SSH and the rest of `harden_ubuntu_kept_packages` as wanted, asks apt what the purge would take, and stops before anything is removed if one of them is in it.
- **minisign comes from universe,** which gets security fixes only through Ubuntu Pro, so fleet-security shows a flaw in it as a Pro-only fix. It stays: installing the fleet agent needs it.
- **nftables is the firewall, not ufw,** so fleet-security's two ufw checks fail here. Turn those two rules off there.

**During the build.** The settings take effect when each VM first boots. sshd and the firewall aren't restarted, so Packer's own SSH session is never cut off. The build user gets passwordless sudo for the build alone (`scripts/base.sh`), and `scripts/generalize.sh` removes that before the image is exported. The admin user's grant (`/etc/sudoers.d/90-op-works`) stays: that user doesn't exist until cloud-init creates it on first boot.

**Services and the firewall (FR-4.1).** A service that runs on the VM opens a port by adding a file such as `/etc/nftables.d/web.nft` that holds `tcp dport 443 accept`. It's included in the input chain, after SSH. Phase 4's roles write these. A service in a Docker container opens its port by publishing it: published ports go through Docker's own forwarding rules, which this role leaves alone. Reloading nftables replaces only this role's table, never Docker's.

**Not here yet.** Kernel and network parameters, file permission sweeps, password policy for local accounts on Debian (there are none: people sign in with keys from cloud-init), and AppArmor profiles. Add them as the owner decides, in the same voice.
