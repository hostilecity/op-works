# UBI-HARDEN: one hardening role for Debian and Ubuntu, to fleet-cmdb's baseline

Implementation details for the GitHub issue with this key. Requirements: FR-8.3, FR-8.2, FR-8.7, OQ-12, OQ-13. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md). Baseline: fleet-security's `docs/operations/ubuntu-image.md`, which wins where this spec differs, and its [ADR 0036](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0036-ubuntu-2604-lts.md), section 9.

## Scope

- **`images/roles/harden/vars/Debian.yml` and `vars/Ubuntu.yml`,** loaded with `include_vars` by `ansible_facts['distribution']`. Any other distribution fails the role, naming it. They hold what differs in the shared tasks: the unattended-upgrades origins.
- **The tasks stay shared:** packages, updates, firewall, SSH, auditd. What only Ubuntu needs is in `tasks/ubuntu.yml`, which never runs on Debian:

| Area | Ubuntu 26.04 | Baseline |
|---|---|---|
| apt sources | `/etc/apt/sources.list.d/ubuntu.sources` (deb822): `resolute resolute-updates resolute-security`, `main restricted universe`, `archive.ubuntu.com` and `security.ubuntu.com`. Remove `/etc/apt/sources.list` if it has entries. No `-backports`, `-proposed` or multiverse | B3 |
| Kernel | Check that `linux-generic` is installed and no `-hwe-` metapackage is; fail otherwise | B2 |
| Unattended upgrades | Ubuntu's `50unattended-upgrades` uses `Allowed-Origins` (release, `-security`, ESM), and these lists add up, so the drop-in starts with `#clear Unattended-Upgrade::Allowed-Origins;` as well as `#clear Unattended-Upgrade::Origins-Pattern;`, then two patterns from vars: `origin=Ubuntu,archive=${distro_codename}-security,label=Ubuntu`, and the same for the release pocket (`archive=${distro_codename}`), as Ubuntu's own file has it: a security update may pull in a new dependency from there, and would otherwise be held back. The release pocket doesn't change after the release (owner, 2026-12-25). `Automatic-Reboot "false"`; `APT::Periodic` on. The template's Debian pattern moves to `vars/Debian.yml` | B5 |
| needrestart | `/etc/needrestart/conf.d/90-homelab.conf`: `$nrconf{restart} = 'l';` | B6 |
| snapd | Purge `snapd`, its snaps and `lxd-installer`; `/etc/apt/preferences.d/90-homelab-no-snapd` with `Pin-Priority: -10`; remove `/snap`, `/var/snap` and `/var/lib/snapd` | B7 |
| Ubuntu Pro | Keep `ubuntu-pro-client` unattached (its status is fleet-cmdb's evidence); `pro config set apt_news=false`; `ENABLED=0` for `motd-news`, and its timer off | B4 |
| AppArmor | Check that it is enabled | B8 |
| Firewall | Purge `ufw`; nftables as on Debian. Docker's rules go through `iptables-nft`, as on Debian | |
| Unneeded services | Purge `multipath-tools`, `open-iscsi`, `apport`, `popularity-contest` and `landscape-common` | |
| Release upgrades | `Prompt=never` in `/etc/update-manager/release-upgrades` | B1 |
| New files | `UMASK 027` in `/etc/login.defs` | |
| New passwords | `libpam-pwquality`, with `cracklib-runtime`, since every password is refused without its dictionary. `/etc/security/pwquality.conf.d/50-homelab.conf`: `minlen = 14`, `minclass = 4`, `maxrepeat = 3`, and no credits. No account has a password: these are for one that somebody sets later | |
| Network after a restart | `updates: network: when: [boot-new-instance]` in `/etc/cloud/cloud.cfg.d/98-homelab-hotplug.cfg`, and cloud-init's udev rule for network cards removed. Without it, cloud-init wrote its own netplan file late in a start and the VM came back with another address, in 7 of 12 CI VMs once the purge had made the initramfs anew. A kernel update makes it anew too | |
| Swap | Nothing to do. The one `/swapfile` that `modules/cloud-init` makes on every instance is allowed, and no other swap (owner, 2026-12-25). UBI-GATES checks it | |
| SSH | The same drop-in in `sshd_config.d` (`sshd -t` still validates). `ssh` is socket-activated on 26.04, so nothing may rely on sshd's `ListenAddress` or `Port` | |
| Time | Keep chrony with NTS (Ubuntu's default). Don't install `systemd-timesyncd`. Ubuntu's NTS pools (OQ-13, answered); the hosts UBI-SPIKE records go into the network baseline grant | |
| sudo | `sudo-rs`: the role writes one rule, `/etc/sudoers.d/90-op-works` (passwordless sudo for the admin user the worker signs in as, `tasks/sudo.yml`), validated with `visudo -cf` (`visudo-rs`); UBI-GATES adds a check that `sudo -n true` works for that user on the clone. `base.sh`'s build-only rule is validated with `visudo -cf`, which is `visudo-rs` | |

- **The README's table** gains a column of CIS Ubuntu Linux 26.04 LTS v1.0.0 section references next to Debian's, as references only, in our own words ("CIS-aligned").

## Edge cases

- **Purging cascades.** Purging a package can remove a metapackage (`ubuntu-server` depends on several of these). The role holds no metapackage back, but it fails if the purge would remove a package that the image needs, such as `openssh-server`, `cloud-init`, `chrony`, `open-vm-tools` or `netplan.io` (`harden_ubuntu_kept_packages`). It checks with `apt-get --simulate` first.
- **`autoremove` after purging** must not take those either, so the role marks each as manually installed. `linux-generic` is one of them, and apt keeps the running kernel.
- **minisign (OQ-12, answered: keep).** It is kept even if it is in universe (enrollment needs it). The README says that fleet-cmdb shows its flaws as Pro-only fixes. `age` and `jq` (backup_agent) are installed by that role on the VM, not baked into the image.
- **Phased updates** are left at Ubuntu's default (B9). `base.sh`'s `full-upgrade` may hold some back; the package list records what was installed.
- **AppArmor** may block a service role's container. Roles add no profiles, and a problem shows up in UBI-ROLES' acceptance runs.
- **Debian must not change.** The Debian image's package list and settings stay the same, which a diff of `packages.txt` before and after shows. The one exception: if fleet-cmdb's `debian-13.yml` disagrees with the Debian image's apt sources, the role writes Debian's sources file the same explicit way (deb822, `trixie trixie-updates trixie-security`), and the README says so.
- **Check mode.** The role runs the same under `--check`. The purge-safety check is read-only.

## Test notes

- ansible-lint at the production profile.
- `ansible-playbook --syntax-check` for both distributions' vars.
- A recorded build of each family in UBI-GATES.
- CI applies the role for real, twice, in a `debian:13` and an `ubuntu:26.04` container (`images/test-harden.sh`). Ubuntu's has the `ubuntu-server` metapackage, everything the role purges, and backports and multiverse on. It checks each row of the table that needs no running system, and that the role stops in time when the purge would take something needed.
- CI's Ubuntu VM (`images/spike-ubuntu2604/ci.py`), over HTTP, applies the role where the image's build does: after `base.sh` and before `generalize.sh`. It starts a clone, where the role must change nothing, restarts it, reads each setting and applies the role once more. It fails when one of them is wrong. The other job, from a CD, applies the role to a clone that isn't hardened yet.

## Open questions

- OQ-12 and OQ-13 are answered (2026-12-08): keep `minisign`; Ubuntu's NTS pools.
