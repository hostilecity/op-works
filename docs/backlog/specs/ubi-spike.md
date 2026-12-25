# UBI-SPIKE: prove an Ubuntu 26.04 image on this ESXi host by hand

Implementation details for the GitHub issue with this key. Requirements: FR-8.2, OQ-11, OQ-12. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md).

Everything else in the milestone builds on what this finds, as VOLUMES-SPIKE does for volumes. Nothing in the console changes.

**CI answers all of it but what only the ESXi host knows** ([answers](#answers), [what is left](#what-is-left-for-the-esxi-host)). The Ubuntu spike workflow (`.github/workflows/ubuntu-spike.yml`, `images/spike-ubuntu2604/ci.py`) installs from Ubuntu's signed ISO in a VM on a GitHub-hosted runner, once with the autoinstall on a CD and once over HTTP, runs `base.sh` and `generalize.sh`, starts a clone with a bigger disk, and tries the hardening role on it. It runs on a pull request that changes the spike or the scripts and role it uses, takes about 14 minutes, and prints its answers in each job's log and summary. `images/spike-ubuntu2604/spike.py` is the hand run on the host ([runbook](../../runbooks/ubuntu-spike.md)), and asks the same questions.

## Answers

Measured in CI on 2026-12-25 with Ubuntu 26.04.1 (cloud-init 26.2, sudo-rs 0.2.13, uutils 0.10.0). The VM has the build VM's hardware (BIOS, pvscsi, vmxnet3 in PCI slot 192) and says that it is VMware's. In the clone, a stand-in for `vmware-rpctool` holds its guestinfo, so cloud-init's VMware datasource itself ran, but not the real way to the host.

| Question | Answer |
|---|---|
| Boot line | `c`, `linux /casper/vmlinuz autoinstall … 'ds=nocloud;s=http://<ip>:<port>/<folder>/' ---`, `initrd /casper/initrd`, `boot`. In single quotes the `;` gets through, and the installer fetched its answers from there. What stands before the `---` doesn't reach the installed system |
| HTTP folder | The installer asks for `meta-data`, `user-data`, `vendor-data` and `network-config`. The last two may be missing: it tries each about ten times, then goes on |
| Password hash | Both let the user in: `$2a$` (Packer's `bcrypt()`) and `$6$` (SHA-512 crypt, the console's worker) |
| The live session | It has its own SSH server and VMware's tools, both started before `early-commands` run. Its SSH answered for some seconds and never let `packer` in. The tools: Packer's vSphere plugin 2.1.2 keeps the first address they report (`step_wait_for_ip.go`), which is the live session's. The installed system asked DHCP with the same client ID (a DUID) and got the same address, so this is a precaution. `systemd.mask=open-vm-tools.service systemd.mask=ssh.service systemd.mask=ssh.socket` before the `---` keeps all three off there, and the installed system starts them as usual |
| OQ-12 | `minisign` and `age` come from universe, `jq` from main (installed already) |
| Kernel | `linux-generic` 7.0.0-56, no HWE package. The ISO's own 7.0.0-30 packages stay until `autoremove` in `generalize.sh` |
| Disk | GPT: `sda1` 1 MB BIOS boot, `sda2` ext4 root, no swap and no `/swap.img`. 3.6 GB used after `base.sh`. The clone's root grew from 15 to 30 GB |
| `base.sh`, `generalize.sh` | Both run to their end. Nothing broke under sudo-rs (`visudo -cf`, `sudo -S`) or uutils, and Packer's shutdown command works. What they do wrong on Ubuntu is in the next three rows |
| Network | **A clone would have none.** `cloud-init clean` runs the installer's hook (`/etc/cloud/clean.d/99-installer`), which deletes its netplan file, and `99-homelab.cfg` stops cloud-init from writing one. That file also names the build VM's MAC address. The spike's own `01-homelab.yaml` (`match: name: "en*"`, `dhcp4`, `dhcp-identifier: mac`) works |
| Time | `base.sh` installs `systemd-timesyncd`, which removes chrony. Before it, chrony runs with NTS: `1` to `4.ntp.ubuntu.com` and `ntp-bootstrap.ubuntu.com`, UDP 123 and TCP 4460 (OQ-13's allowances) |
| Leftovers | cloud-init: the hook removes `00-subiquity-disable-cloudinit-networking.cfg`, `20-disable-cc-dpkg-grub.cfg` and `99-installer.cfg`. `curtin-preserve-sources.cfg` and the hook stay. `/etc/hostname` stays `ubuntu2604` until cloud-init sets the clone's. The machine ID and the SSH host keys are new on the clone, and the build user is gone |
| apt sources | The installer enables `resolute-backports` and `multiverse`. **A first boot writes them back** when no `preserve_sources_list: true` is set: the image's sources stayed with the installer's `curtin-preserve-sources.cfg`, came back without it (as ADR 0020 section 5 plans), and stayed with our own `apt: preserve_sources_list: true` |
| The clone | `ens192`; `DataSourceVMware`, `done` with no warnings; user data overwritten; `check-clone.sh` passes but for "expected one partition on sda, found 2" (the BIOS boot partition). The test boot's own script (ADR 0014) runs and reports |
| Hardening role | No task fails on Ubuntu, and the clone comes back after a restart with SSH and the default-deny firewall |
| Ubuntu Pro | Client 37.2, not attached, `/var/lib/ubuntu-advantage/status.json`. `apt_news` and `motd-news` are on. `pro attach` refuses `--assume-yes` ("unrecognized arguments"); it has `--attach-config`, `--no-auto-enable` and `--format` |
| needrestart | 3.11 with nothing set in `conf.d`; apt's hook runs it with `-m u` |
| Time it takes | 6 to 10 minutes to install, 1 to 2 for the scripts, under one for the clone's first boot |

**For UBI-HARDEN,** what the role leaves as it was:

- `/etc/apt/sources.list.d/ubuntu.sources` with backports and multiverse, and `Prompt=lts`.
- snapd with three snaps (`snapd`, `core24`, `hwctl`), `lxd-installer`, `ufw`, `multipath-tools`, `open-iscsi`, `apport`, `landscape-common`. Purging all of them (simulated) also removes the `ubuntu-server` metapackages and nothing the image needs. `popularity-contest` isn't installed.
- needrestart's mode, `apt_news` and `motd-news`.
- No `UMASK` in `/etc/login.defs`, and no `libpam-pwquality`.
- Automatic updates take `resolute-security` and `resolute`, as `vars/Ubuntu.yml` means them to. UBI-GATES expects the security pocket only: one of the two must change.

## What is left for the ESXi host

| Question | Does the console's first Ubuntu build and its test boot (ADR 0014) answer it? |
|---|---|
| The guest ID (OQ-11) | Yes. If the host refuses `ubuntu64Guest`, Packer stops as it makes the VM, before anything is installed, with the host's words in the run's log |
| The tools telling Packer the installed system's address | Yes: the build goes on, or stops at its time limit |
| The interface's name | Not needed: the netplan file matches `en*`. The test boot fails when its VM gets no address |
| Guestinfo through the real `vmware-rpctool` | Reading it: yes, since the test boot's script comes from the user data. Overwriting it: **no**, no gate looks. The worker can read `guestinfo.userdata` where it reads the gates |
| Export to an OVA and deploying from it | Yes: the same steps as Debian's |
| Protected Network's way to `archive.ubuntu.com` and `security.ubuntu.com` on port 80 | Yes: the install stops with `fallback: abort` |
| TCP 4460 for NTS | No: nothing reports it. One command from a VM there, in the runbook |

**So the hand run can be dropped.** Its 2.7 GB up and the image down and up again go over the VPN; the worker does the same inside the homelab. First, UBI-TEMPLATE needs the boot line above, a netplan file, chrony kept and `preserve_sources_list`; the test boot needs the family's guest ID; and the family must be enabled, since Build now takes only enabled ones. The owner decides; `spike.py` stays until then.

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

CI's answers are above; a hand run's go in the issue. Record the commands and outputs in the issue. UBI-TEMPLATE builds the real template from what this one finds.

## Open questions

OQ-12 is answered above. OQ-11, the guest ID, waits for the host.
