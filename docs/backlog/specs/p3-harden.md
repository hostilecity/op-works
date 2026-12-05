# P3-HARDEN: CIS-aligned hardening role

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-3.4).

## Context

fleet-cmdb ADR 0010 sets the wording rule.

## Scope

- Role in `images/roles/harden/`, run by Packer's Ansible provisioner.
- Firewall opens only SSH by default; services declare their ports (FR-4.1).

## Acceptance criteria

- [ ] The role applies key-only SSH without root login, unattended security updates, a default-deny firewall, auditd and a minimal package set.
- [ ] No CIS benchmark text is copied; CIS section numbers appear only as references.

## Notes from implementation

- **Where it runs.** `images/harden.yml` runs the role `images/roles/harden` through Packer's Ansible provisioner (plugin `github.com/hashicorp/ansible`, pinned below 2.0). It runs after `base.sh` and the package list, and before `generalize.sh`.
  - It connects through Packer's own SSH session (`use_proxy`), so no password goes to Ansible.
  - The build user has passwordless sudo only for the build: `base.sh` adds it, `generalize.sh` removes it, and the user itself is removed on each VM's first boot.
  - The worker image already has Ansible (`/opt/ansible`, hash-pinned).
- **What it applies** (FR-3.4's starting set), all in the owner's words:
  - **Packages:** purges old clear-text clients and servers (telnet, rsh, talk, NIS, TFTP, xinetd, rpcbind) and desktop discovery and printing (avahi, CUPS), if present, then autoremoves.
  - **SSH:** a drop-in with keys only, no root login, no empty passwords, no host-based trust, no X11 forwarding or user environment, 4 tries, 30 s to sign in, idle sessions dropped after about 10 minutes, and verbose logs. It's checked with `sshd -t`.
  - **Updates:** unattended-upgrades from Debian's security archive only, daily, with no automatic reboot.
  - **Firewall:** nftables, input policy drop. It allows loopback, replies, the ICMP and ICMPv6 that IPv4 and IPv6 need, and SSH. `include "/etc/nftables.d/*.nft"` lets services declare their ports (FR-4.1). Forward is dropped and outbound is open. It's checked with `nft -c`, and enabled at boot.
  - **auditd:** rules keyed by purpose: identity, privileges, sshd, time-change, logins, modules and firewall. Loaded at boot.
- **During the build** nothing is restarted: sshd and the firewall take effect at each VM's first boot, so Packer's session is never cut off.
- **The wording rule.** The role and its README say "CIS-aligned" and cite benchmark areas by name only. Section numbers are left for the owner to add against the licensed edition in use, because they couldn't be checked here, and a wrong number would mislead. No benchmark text is copied. Infra CI fails if `images/` calls the hardening "compliant".
- **Checks.** Infra CI runs `ansible-lint --profile production` and `ansible-playbook --syntax-check` on the role, and a full `packer validate` with the provisioner. The nftables rules were checked with `nft -c`, with and without a service file. The role runs for real on the next image build (P3-BUILD), and the test boot (P3-GATES) checks the result on a VM.
- **Images page.** The image's Harden step shows "Applied" once the build that ran it succeeds.
