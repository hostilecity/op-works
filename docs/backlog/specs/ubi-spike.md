# UBI-SPIKE: prove an Ubuntu 26.04 image on this ESXi host by hand

Implementation details for the GitHub issue with this key. Requirements: FR-8.2, OQ-11, OQ-12. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md).

Everything else in the milestone builds on what this finds, as VOLUMES-SPIKE does for volumes. Nothing in the console changes.

**CI answers all of it but what only the ESXi host knows** ([answers](#answers), [what is left](#what-is-left-for-the-esxi-host)). The Ubuntu spike workflow (`.github/workflows/ubuntu-spike.yml`, `images/spike-ubuntu2604/ci.py`) installs from Ubuntu's signed ISO in a VM on a GitHub-hosted runner, once with the autoinstall on a CD and once over HTTP, runs `base.sh` and `generalize.sh`, starts a clone with a bigger disk, and tries the hardening role on it. It runs on a pull request that changes the spike or the scripts and role it uses, takes 12 to 16 minutes, and prints its answers in each job's log and summary. `images/spike-ubuntu2604/spike.py` was the hand run on the host, and asks the same questions.

**The hand run is dropped** (owner, 2026-12-25): the console's first Ubuntu build answers what is left. Since UBI-TEMPLATE, the HTTP job installs from the image's own template, `images/ubuntu2604/`. The answers below are from before it.

## Answers

Measured in CI on 2026-12-25 with Ubuntu 26.04.1 (cloud-init 26.2, sudo-rs 0.2.13, uutils 0.10.0). The VM has the build VM's hardware (BIOS, pvscsi, vmxnet3 in PCI slot 192) and says that it is VMware's. In the clone, a stand-in for `vmware-rpctool` holds its guestinfo, so cloud-init's VMware datasource itself ran, but not the real way to the host.

| Question | Answer |
|---|---|
| Boot line | `c`, `linux /casper/vmlinuz autoinstall … 'ds=nocloud;s=http://<ip>:<port>/<folder>/' ---`, `initrd /casper/initrd`, `boot`. In single quotes the `;` gets through, and the installer fetched its answers from there. What stands before the `---` doesn't reach the installed system |
| HTTP folder | The installer asks for `meta-data`, `user-data`, `vendor-data` and `network-config`. The last two may be missing: it tries each about ten times, then goes on |
| Password hash | Both let the user in: `$2a$` (Packer's `bcrypt()`) and `$6$` (SHA-512 crypt, the console's worker) |
| The live session | It has its own SSH server and VMware's tools. Before `early-commands` ran, SSH was up and answered for some seconds, but never let `packer` in; the tools had been started (and had failed, as everywhere in CI). Runs [51721018738](https://github.com/hostilecity/op-works/actions/runs/51721018738) and [51724147765](https://github.com/hostilecity/op-works/actions/runs/51724147765) show this; later runs can't, because the boot line now has `systemd.mask=open-vm-tools.service systemd.mask=ssh.service systemd.mask=ssh.socket` before the `---`, which keeps all three from starting there. They aren't masked on the installed system. The masks are a precaution: Packer's vSphere plugin 2.1.2 keeps the first address the tools report (`step_wait_for_ip.go`), and the installed system asked DHCP with the live session's client ID (a DUID) and got its address |
| First sign-in | Packer can sign in while cloud-init is still at work: its status was `running` in about a third of the jobs and `disabled` in the others, although it ran in those too. So UBI-TEMPLATE runs `cloud-init status --wait` before `base.sh`, and checks that it does wait when the status is `disabled`. It doesn't: the installer has the first boot write `/etc/cloud/cloud-init.disabled`, and from then on `--wait` returns at once. So `wait-first-boot.sh` waits for `/run/cloud-init/result.json` |
| OQ-12 | `minisign` and `age` come from universe, `jq` from main (installed already) |
| Kernel | `linux-generic` 7.0.0-56, no HWE package. The ISO's own 7.0.0-30 packages stay until `autoremove` in `generalize.sh` |
| Disk | GPT: `sda1` 1 MB BIOS boot, `sda2` ext4 root, no swap and no `/swap.img` on the build VM. 3.6 GB used after `base.sh`. The clone's root grew from 15 to 30 GB. The clone has swap: `/swapfile`, which `modules/cloud-init` makes on every VM ([open question](#open-questions)) |
| `base.sh`, `generalize.sh` | Both run to their end. Nothing broke under sudo-rs (`visudo -cf`, `sudo -S`) or uutils, and Packer's shutdown command works. What they do wrong on Ubuntu is in the next four rows |
| Network | **A clone would have none.** `cloud-init clean` runs the installer's hook (`/etc/cloud/clean.d/99-installer`), which deletes its netplan file, and `99-homelab.cfg` stops cloud-init from writing one. That file also names the build VM's MAC address. The spike's own `01-homelab.yaml` (`match: name: "en*"`, `dhcp4`, `dhcp-identifier: mac`) works |
| Time | `base.sh` installs `systemd-timesyncd`, which removes chrony. Before it, chrony runs with NTS: `1` to `4.ntp.ubuntu.com` and `ntp-bootstrap.ubuntu.com`, UDP 123 and TCP 4460 (OQ-13's allowances) |
| Leftovers | cloud-init: the hook removes `00-subiquity-disable-cloudinit-networking.cfg`, `20-disable-cc-dpkg-grub.cfg` and `99-installer.cfg`. `curtin-preserve-sources.cfg` and the hook stay. `/etc/hostname` is `ubuntu2604` in the image, and the clone's own name after its first boot. The machine ID and the SSH host keys are new on the clone, and the build user is gone |
| apt sources | The installer enables `resolute-backports` and `multiverse`. **A first boot writes them back** when no `preserve_sources_list: true` is set: the image's sources stayed with the installer's `curtin-preserve-sources.cfg`, came back without it (as ADR 0020 section 5 plans), and stayed with our own `apt: preserve_sources_list: true` |
| The clone | `ens192`; `DataSourceVMware`, `done` with no warnings; user data overwritten; `check-clone.sh` passes but for "expected one partition on sda, found 2" (the BIOS boot partition). The test boot's own script (ADR 0014) runs and reports |
| VMware's tools | **Not seen running.** `open-vm-tools.service` fails in every run, on the build VM, on the clone and after the hardening role: `vmtoolsd` exits with status 1. Probably because no VMware host is behind it, but the logs don't prove that |
| Hardening role | No task fails on Ubuntu, and the clone comes back after a restart with SSH and the default-deny firewall. The only failed unit is `open-vm-tools.service`, which failed before the role too |
| Ubuntu Pro | Client 37.2, not attached, `/var/lib/ubuntu-advantage/status.json`. `apt_news` and `motd-news` are on. `pro attach` refuses `--assume-yes` ("unrecognized arguments"); it has `--attach-config`, `--no-auto-enable` and `--format`. `pro detach` takes `--assume-yes`: without root, it gets past the options and asks for root. Nothing was attached or detached |
| needrestart | 3.11 with nothing set in `conf.d`; apt's hook runs it with `-m u` |
| Time it takes | 6 to 10 minutes to install, 1 to 2 for the scripts, under one for the clone's first boot |

**For UBI-HARDEN,** what the role leaves as it was, read again after the role and a restart:

- `/etc/apt/sources.list.d/ubuntu.sources` with backports and multiverse, and `Prompt=lts`.
- snapd with three snaps (`snapd`, `core24`, `hwctl`), `lxd-installer`, `ufw`, `multipath-tools`, `open-iscsi`, `apport`, `landscape-common`. Purging all of them (simulated) also removes the `ubuntu-server` metapackages and nothing the image needs. `popularity-contest` isn't installed.
- needrestart's mode, `apt_news` and `motd-news`.
- No `UMASK` in `/etc/login.defs`, and no `libpam-pwquality`.
- `unattended-upgrades` takes `resolute-security` and `resolute`, as `vars/Ubuntu.yml` means it to ([open question](#open-questions)).

## What is left for the ESXi host

| Question | Does the console's first Ubuntu build and its test boot (ADR 0014) answer it? |
|---|---|
| The guest ID (OQ-11) | Yes. If the host refuses `ubuntu64Guest`, Packer stops as it makes the VM, before anything is installed, with the host's words in the run's log |
| VMware's tools running, on the build VM and on a hardened clone | Yes. Packer waits for the address they report, and so does the test boot's Terraform. The `boots` gate looks for them too |
| The interface's name | Not needed: the netplan file matches `en*`. The test boot fails when its VM gets no address |
| Guestinfo through the real `vmware-rpctool` | Reading it: yes, since the test boot's script comes from the user data. Overwriting it: **no**, no gate looks. The worker can read `guestinfo.userdata` where it reads the gates |
| Export to an OVA and deploying from it | Yes: the same steps as Debian's |
| The build network's way to the preseed server, and to `archive.ubuntu.com` and `security.ubuntu.com` on port 80 | **Only as a timeout.** `fallback: abort` stops the installer inside the VM, and Packer doesn't see that. It waits for an address until `ip_wait_timeout`, says "timeout waiting for IP address" and removes the VM. A wrong preseed address, a mistake in the autoinstall and a blocked mirror all look alike |
| TCP 4460 for NTS | No: nothing reports it. One command from a VM on that network, in the runbook |

**So the hand run can be dropped, once the list below is done.** Its 2.7 GB up and the image down and up again go over the VPN; the worker does the same inside the homelab. **The owner dropped it on 2026-12-25.** `spike.py` stays only because `ci.py` uses parts of it.

### What must be true first

UBI-TEMPLATE (#166) did the template's part, the network check's two hosts, the guest ID and the check of the user data. For a failed install, [the runbook](../../runbooks/ubuntu-image.md) tells the owner to watch the VM's screen, and has the three looks before the first build. Below is the list as this spike left it.

**In the template (UBI-TEMPLATE):**

- The boot line above, a netplan file written after `cloud-init clean`, chrony kept, our own `preserve_sources_list: true`, and the wait for cloud-init before `base.sh`.
- `ip_wait_timeout` and `ssh_timeout` of 60 minutes, as the spike's template has. The plugin's default for the first is 30, and an install can take 25.
- A way to see why an install failed: a picture of the VM's console before Packer removes it. Until there is one, somebody watches the console in ESXi's host client during the first build.

**The network the builds are on,** `IMAGE_BUILD_NETWORK` or else Protected Network:

- Rules out to `archive.ubuntu.com` and `security.ubuntu.com` on port 80. Every tenant already has one for the NTS servers above (UDP 123 and TCP 4460, `tf-config/modules/tenant`); Protected Network needs its own. The image tenant's (`docs/runbooks/image-tenant.md`) let it reach `deb.debian.org` only.
- The network check (`tf-config/test-boot/main.tf`) tries only `deb.debian.org:80`: it needs Ubuntu's two hosts for Ubuntu. It also needs an image of the same family to make its VM from, so before the first Ubuntu build it says "isn't checked". Check by hand then ([runbook](../../runbooks/ubuntu-image.md)).

**The ESXi datastore:**

- About 40 GB free (25 for this build alone), looked at by hand before the first build. The worker checks only its own volume, and a full datastore can stop other VMs.
- Somebody deletes old ISOs. Packer leaves the ISO in `packer_cache`: it removes only a CD that it made itself. Each point release leaves 2.7 GB more.

**The console:**

- The test boot passes the family's guest ID, and checks that `guestinfo.userdata` was overwritten.
- The family is enabled, since Build now takes only enabled ones. That comes before UBI-GATES, which `config/image_families.yml` waits for, and it also puts Ubuntu in Sunday's schedule. **So no Ubuntu image is promoted until UBI-HARDEN and the baseline gate are in.**

### Follow-ups in other files

What this found wrong elsewhere. Each is corrected by the change that builds on it, not here. UBI-TEMPLATE corrected its own rows and ADR 0020's:

| File | Now | Should be |
|---|---|---|
| `ubi-pro.md`, Attach, and ADR 0022, "Token delivery" | `pro attach --attach-config … --assume-yes --format json` | Without `--assume-yes`. `pro detach --assume-yes` is right in both |
| ADR 0020, section 5 | Removes `curtin-preserve-sources.cfg`, with nothing in its place | Our own `apt: preserve_sources_list: true` replaces it. The other names there are `00-subiquity-disable-cloudinit-networking.cfg`, `20-disable-cc-dpkg-grub.cfg` and `99-installer.cfg`, which `cloud-init clean` removes, with the netplan file |
| `ubi-template.md`, "removes the installer's cloud-init files (UBI-SPIKE's list)" | Points to that list | The same: `preserve_sources_list: true`, and the netplan file written after `cloud-init clean` |
| `ubi-template.md`, "The boot command" | No masks | The three `systemd.mask=` words before the `---` |
| `ubi-template.md`, "Size" | "The datastore copy Packer uploads is removed by Packer" | It stays in `packer_cache` |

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

For the owner, both about UBI-GATES' baseline gate, which would fail every Ubuntu build as it is written:

- **Swap.** The gate wants no swap file or swap partition. Its test VM gets the user data of any new VM, which makes `/swapfile`, and `check-clone.sh` requires that file.
- **Automatic updates.** The gate wants the security pocket only. UBI-HARDEN and the role take the release pocket too, for a security update's new dependencies.
