# UBI-HARDEN: one hardening role for Debian and Ubuntu, to fleet-cmdb's baseline

Implementation details for the GitHub issue with this key. Requirements: FR-8.3, FR-8.2, FR-8.7, OQ-12, OQ-13. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md). Baseline: fleet-cmdb's [ADR 0036](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0036-ubuntu-2604-lts.md), section 9.

## Scope

- **`images/roles/harden/vars/Debian.yml` and `vars/Ubuntu.yml`,** loaded with `include_vars` by `ansible_facts['distribution']`. Any other distribution fails the role, naming it. The variables:
  - the unattended-upgrades origins;
  - the packages to purge;
  - the time service;
  - the apt sources file;
  - the CIS benchmark each reference cites.
- **The tasks stay shared:** packages, updates, firewall, SSH, auditd. They are added to only where Ubuntu needs more:

| Area | Ubuntu 26.04 | Baseline |
|---|---|---|
| apt sources | `/etc/apt/sources.list.d/ubuntu.sources` (deb822): `resolute resolute-updates resolute-security`, `main restricted universe`, `archive.ubuntu.com` and `security.ubuntu.com`. Remove `/etc/apt/sources.list` if it has entries. No `-backports`, `-proposed` or multiverse | B3 |
| Kernel | Check that `linux-generic` is installed and no `-hwe-` metapackage is; fail otherwise | B2 |
| Unattended upgrades | Ubuntu's `50unattended-upgrades` uses `Allowed-Origins` (release, `-security`, ESM), and these lists add up, so the drop-in starts with `#clear Unattended-Upgrade::Allowed-Origins;` as well as `#clear Unattended-Upgrade::Origins-Pattern;`, then two patterns from vars: `origin=Ubuntu,archive=${distro_codename}-security,label=Ubuntu`, and the same for the release pocket (`archive=${distro_codename}`), as Ubuntu's own file has it: a security update may pull in a new dependency from there, and would otherwise be held back. The release pocket doesn't change after the release. `Automatic-Reboot "false"`; `APT::Periodic` on. The template's Debian pattern moves to `vars/Debian.yml` | B5 |
| needrestart | `/etc/needrestart/conf.d/90-homelab.conf`: `$nrconf{restart} = 'l';` | B6 |
| snapd | Purge `snapd` and `lxd-installer`; `/etc/apt/preferences.d/90-homelab-no-snapd` with `Pin-Priority: -10`; remove `/snap`, `/var/snap` and `/var/lib/snapd` | B7 |
| Ubuntu Pro | Keep `ubuntu-pro-client` unattached (its status is fleet-cmdb's evidence); `pro config set apt_news=false`; disable `motd-news.timer` | B4 |
| AppArmor | Check that it is enabled | B8 |
| Firewall | Purge `ufw`; nftables as on Debian. Docker's rules go through `iptables-nft`, as on Debian | |
| Unneeded services | Purge `multipath-tools`, `open-iscsi`, `apport`, `popularity-contest`, `landscape-common` and `ubuntu-release-upgrader-core`'s prompt (`Prompt=never`) | |
| SSH | The same drop-in in `sshd_config.d` (`sshd -t` still validates). `ssh` is socket-activated on 26.04, so nothing may rely on sshd's `ListenAddress` or `Port` | |
| Time | Keep chrony with NTS (Ubuntu's default). Don't install `systemd-timesyncd`. Ubuntu's NTS pools (OQ-13, answered); the hosts UBI-SPIKE records go into the network baseline grant | |
| sudo | `sudo-rs`: the role writes one rule, `/etc/sudoers.d/90-op-works` (passwordless sudo for the admin user the worker signs in as, `tasks/sudo.yml`), validated with `visudo -cf` (`visudo-rs`); UBI-GATES adds a check that `sudo -n true` works for that user on the clone. `base.sh`'s build-only rule is validated with `visudo -cf`, which is `visudo-rs` | |

- **The README's table** gains a column of CIS Ubuntu Linux 26.04 LTS v1.0.0 section references next to Debian's, as references only, in our own words ("CIS-aligned").

## Edge cases

- **Purging cascades.** Purging a package can remove a metapackage (`ubuntu-server` depends on several of these). The role holds no metapackage back, but it fails if the purge would remove `openssh-server`, `cloud-init`, `open-vm-tools`, `nftables`, `unattended-upgrades` or `needrestart`. It checks with `apt-get -s` first.
- **`autoremove` after purging** must not remove `linux-generic` or the running kernel.
- **minisign (OQ-12, answered: keep).** It is kept even if it is in universe (enrollment needs it). The README says that fleet-cmdb shows its flaws as Pro-only fixes. `age` and `jq` (backup_agent) are installed by that role on the VM, not baked into the image.
- **Phased updates** are left at Ubuntu's default (B9). `base.sh`'s `full-upgrade` may hold some back; the package list records what was installed.
- **AppArmor** may block a service role's container. Roles add no profiles, and a problem shows up in UBI-ROLES' acceptance runs.
- **Debian must not change.** The Debian image's package list and settings stay the same, which a diff of `packages.txt` before and after shows. The one exception: if fleet-cmdb's `debian-13.yml` disagrees with the Debian image's apt sources, the role writes Debian's sources file the same explicit way (deb822, `trixie trixie-updates trixie-security`), and the README says so.
- **Check mode.** The role runs the same under `--check`. The purge-safety check is read-only.

## Test notes

- ansible-lint at the production profile.
- `ansible-playbook --syntax-check` for both distributions' vars.
- A recorded build of each family in UBI-GATES.
- CI runs the role's tasks in check mode against `debian:13` and `ubuntu:26.04` containers (no systemd), for the parts that need no systemd (the sources, needrestart's file, the pins and the purge list).

## Open questions

- OQ-12 and OQ-13 are answered (2026-12-08): keep `minisign`; Ubuntu's NTS pools.
