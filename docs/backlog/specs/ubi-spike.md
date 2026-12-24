# UBI-SPIKE: prove an Ubuntu 26.04 image on this ESXi host by hand

Implementation details for the GitHub issue with this key. Requirements: FR-8.2, OQ-11, OQ-12. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md).

Everything else in the milestone builds on what this finds, as VOLUMES-SPIKE does for volumes. A hand run on the homelab with local Packer: nothing in the console changes. `images/spike-ubuntu2604/spike.py` runs it and collects the answers ([runbook](../../runbooks/ubuntu-spike.md)).

## Scope

1. **A minimal template, `images/spike-ubuntu2604/`.** It uses the `vsphere-iso` plugin pin from `debian13.pkr.hcl` (below 2.2.0, for standalone ESXi), BIOS, pvscsi, vmxnet3, and 4 GB of memory (the live installer needs more than Debian's netinst). It boots `ubuntu-26.04.1-live-server-amd64.iso` with the autoinstall on a second CD labelled `cidata`: `user-data` plus an empty `meta-data`. Not over HTTP, as the build VM can't reach a laptop on the VPN.
2. **Find the boot line that works.** The GRUB console (`c`), `linux /casper/vmlinuz autoinstall ---`, `initrd /casper/initrd`, `boot`. The real template fetches its autoinstall from the preseed server with `'ds=nocloud;s=http://<ip>:<port>/<folder>/'`, so record whether GRUB passes a quoted `;`.
3. **The autoinstall.** A direct storage layout (GPT with `bios_grub`, then one ext4 root, no LVM, and `swap: {size: 0}`; check the clone has no `/swap.img`), `kernel: package: linux-generic`, `refresh-installer: update: no`, `apt: geoip: false`, a `packer` identity from a crypt hash (record whether `bcrypt()`'s `$2a$` hash lets the user in, or SHA-512 crypt is needed), `ssh: install-server: true`, and `late-commands` that keep the installer's own SSH out of Packer's way. Record how Packer avoids connecting to the live session's SSH before the installed system boots.
4. **Run the Debian scripts unchanged.** Run `base.sh`, the hardening role (expect failures to fix in UBI-HARDEN) and `generalize.sh`, and record every command that behaves differently under `sudo-rs` (`visudo -cf`) and uutils (`truncate`, `ln`, `install`, `stat`).
5. **Installer leftovers.** List everything the installer leaves that a clone must not inherit: the files under `/etc/cloud/cloud.cfg.d/` that the installer wrote, `/etc/netplan/*` (does it match the build VM's MAC address?), `/etc/hostname`, `/etc/machine-id`, `/var/lib/cloud`, `/etc/ssh/ssh_host_*`, apt sources (are `-backports` and `multiverse` in the deb822 file?), the `snapd` seed, and `/etc/update-manager/release-upgrades`.
6. **Deploy a clone and run `images/check-clone.sh`.** Deploy from the OVA with `tf-config/test-boot` (or the volumes spike's root), with a 30 GB disk, then record:
   - Does the network come up on `ens192`?
   - Does cloud-init use the VMware datasource and redact guestinfo?
   - Does the root grow, and are the machine ID and host keys new?
   - Is the build user removed?
   - What does `cloud-init status --long` show: `done`, or `degraded done` with warnings?
7. **Answer the open questions.**
   - The guest ID the host accepts: try `ubuntu64Guest`, record the error if refused (OQ-11).
   - The component `minisign`, `age` and `jq` come from: `apt-cache policy` (OQ-12).
   - The kernel metapackage installed: `linux-generic` or `linux-virtual`. fleet-cmdb's B2 needs to know.
   - The Pro client's status file path, and whether `apt_news` and `motd-news` are on.
   - needrestart's files.
8. **Share the findings.** Post them on fleet-cmdb's UB-SPIKE (#379): it records the same packaging facts and needs the kernel metapackage and the Pro and needrestart paths.

## Edge cases to look for

- The live ISO's GRUB menu differs between 26.04 and 26.04.1, so the boot line must not rely on menu positions.
- The live installer has an SSH server of its own. If Packer connects to it during the install, the build "succeeds" on the wrong system. Use a different user there, or stop it in `early-commands`.
- The ISO stays attached after the install. Check that the installed system boots from disk, not the ISO, and that the export has no CD-ROM pointing at the datastore.
- The installer reaches the archive during the install (`updates: security`). The build VM's network must reach `archive.ubuntu.com` and `security.ubuntu.com` on 80 and 443 through OPNsense.
- `growpart` must work on a GPT disk with `bios_grub` first and the root last.
- Clock: the agent-verify gate needs a correct clock. chrony with NTS may not sync if TCP 4460 is blocked; record what happens, and record the full contents of `/etc/chrony/sources.d/` (every NTS server and any bootstrap server) for OQ-13's firewall allowances.

## Test notes

Record the commands and outputs in the issue. UBI-TEMPLATE builds the real template from what this one finds.

## Open questions

OQ-11 and OQ-12, answered here.
