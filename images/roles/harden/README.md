# harden: the image's CIS-aligned hardening

The weekly image runs this role during its build (P3-BUILD), through Packer's Ansible provisioner (`images/harden.yml`). It covers FR-3.4's starting set. Every VM made from the image has it from its first boot.

**Wording (fleet-cmdb ADR 0010).** The role is *CIS-aligned*, never "compliant". It is written in the owner's own words. No CIS benchmark text is copied into it, its comments or this file. The CIS Debian Linux Benchmark is cited only to say which area a task belongs to. Section numbers can be added beside those areas when they are checked against the licensed edition in use. They are references only.

| What | Task file | Benchmark area (reference only) |
|---|---|---|
| A minimal package set: old clear-text clients and servers, discovery and printing removed if present, then what nothing depends on | `tasks/packages.yml` | Services; Service Clients |
| Key-only SSH, no root login, no empty passwords or host-based trust, fewer tries, idle sessions dropped, verbose sign-in logs | `tasks/ssh.yml` | Configure SSH Server |
| Security updates from the distribution's security archive installed daily, with no automatic reboot | `tasks/updates.yml` | Configure Software Updates |
| A default-deny firewall (nftables): inbound only SSH, loopback, replies, DHCPv6 replies and the ICMP each protocol needs, plus what a service declares in `/etc/nftables.d/*.nft`. Forwarded traffic is left to Docker. | `tasks/firewall.yml` | Host Based Firewall |
| Passwordless sudo for the admin user cloud-init creates (`harden_admin_user`, from Packer's `admin_user`), as which the console's worker runs Ansible. Its account has no password and SSH takes keys only. | `tasks/sudo.yml` | Configure Privilege Escalation: a deliberate departure. This user's sudo asks for no password, because its account has none and SSH takes keys only (owner, 2026-12-11) |
| auditd, recording changes to accounts, sudo and SSH settings, the clock, sign-ins, kernel modules and the firewall | `tasks/auditd.yml` | Configure System Accounting |

**Debian and Ubuntu.** The tasks are shared. What differs is in `vars/Debian.yml` and `vars/Ubuntu.yml`, chosen by the distribution; any other stops the role. On Ubuntu, unattended upgrades take the release pocket beside the security one, as Ubuntu's own settings do: a security update may need a new dependency from it, and it doesn't change after the release. Ubuntu isn't built yet, and its part is untried on a VM (UBI-HARDEN).

**During the build.** The settings take effect when each VM first boots. sshd and the firewall aren't restarted, so Packer's own SSH session is never cut off. The build user gets passwordless sudo for the build alone (`scripts/base.sh`), and `scripts/generalize.sh` removes that before the image is exported. The admin user's grant (`/etc/sudoers.d/90-op-works`) stays: that user doesn't exist until cloud-init creates it on first boot.

**Services and the firewall (FR-4.1).** A service that runs on the VM opens a port by adding a file such as `/etc/nftables.d/web.nft` that holds `tcp dport 443 accept`. It's included in the input chain, after SSH. Phase 4's roles write these. A service in a Docker container opens its port by publishing it: published ports go through Docker's own forwarding rules, which this role leaves alone. Reloading nftables replaces only this role's table, never Docker's.

**Not here yet.** Kernel and network parameters, file permission sweeps, password policy for local accounts (there are none: people sign in with keys from cloud-init), and AppArmor profiles. Add them as the owner decides, in the same voice.
