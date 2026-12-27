# ADR 0020: Images come in families; Ubuntu 26.04 LTS is the second, built to fleet-cmdb's baseline

- Status: Proposed (owner's request of 2026-12-07)
- Decision issue: DEC-20 (UBI-SPIKE)
- Requirements: `FR-8.1` to `FR-8.7`, `FR-3.1`, `FR-3.3`, `FR-2.1`, `FR-4.1`, `AC-8.1` to `AC-8.5`
- Amends: [ADR 0005](0005-weekly-image-from-iso.md) (one weekly build per family, not one image), [ADR 0014](0014-image-test-boot.md) (gates per family, with a baseline gate)
- Depends on: fleet-cmdb's [ADR 0036](https://github.com/hostilecity/fleet-cmdb/blob/main/docs/decisions/0036-ubuntu-2604-lts.md) (accepted 2026-12-07), which puts Ubuntu 26.04 LTS in the fleet profile and names the baseline op-works' images keep to (its section 9, B1 to B10)

## Context

The owner wants Ubuntu 26.04 LTS beside Debian 13: hardened images built weekly, and a choice of OS when requesting a VM (owner, 2026-12-07). fleet-cmdb decided the same day to support Ubuntu 26.04 LTS on x86_64 with full feature parity, "opinionated as we will be building the hardened images in opworks". It wants one view across distributions, and it wrote down the baseline it assumes op-works' Ubuntu image keeps (its B1 to B10). A host built otherwise shows a deviation there.

Everything in op-works assumes one image today:

- the `images` table and its version names (`debian13-…`);
- one promoted default;
- `ImageBuildJob`, with Debian's `SHA256SUMS` and its netinst ISO;
- `debian13.pkr.hcl` and its preseed;
- `VmRequest::GUEST_ID`;
- the hardening role's Debian-only origins;
- the docker role's Debian repository;
- the test boot's gates.

What Ubuntu 26.04 LTS changes for an image builder (checked 2026-12-07):

- **Installer.** The server ISO is the live installer, configured by autoinstall, a cloud-init `#cloud-config` read through the NoCloud datasource (`autoinstall ds=nocloud;s=<url>/`). There is no preseed. The current ISO is the 26.04.1 point release, `ubuntu-26.04.1-live-server-amd64.iso` (about 2.7 GB), listed with the 26.04 ISO in `releases.ubuntu.com/26.04/`.
- **Userland.**
  - `sudo` is `sudo-rs`.
  - Most core utilities are uutils, a Rust rewrite; `cp`, `mv` and `rm` stay GNU in 26.04.
  - chrony with NTS replaces `systemd-timesyncd`.
  - `ssh` is socket-activated.
  - snapd, multipathd, ufw and the Ubuntu Pro client are installed by default.
  - The default apt sources include `-backports` and `multiverse`.
  - The installer leaves cloud-init configuration of its own that would override the image's datasource.
- **Support.**
  - Standard security maintenance runs to May 2031, for the main component only: universe gets fixes only through Ubuntu Pro.
  - GA kernel 7.0; HWE kernels roll forward with each point release from 26.04.2.
- **Docker** publishes packages for Ubuntu Resolute 26.04.

## Decision

### 1. Image families

A **family** is an OS and release that images are built for: `debian13` and `ubuntu2604`. It is a row in a reviewed file, `config/image_families.yml`, not a database setting. Each family has:

- a label;
- the vSphere guest ID;
- the Packer template;
- the version prefix;
- where its ISO and checksums come from;
- when its support ends;
- whether it is enabled;
- the first fleet agent release that installs on it (empty until fleet-cmdb releases one).

Each image belongs to one family. Within a family:

- **Promotion:** there is one default.
- **Retention:** today's rule, applied per family: the default, the newest build, anything in use, and anything younger than the retention period are kept.
- **Overdue alert:** raised per family.

A request picks a family; the instance keeps it for its life. A family is never inferred from an image's name. The six VMs that exist today are recorded as `debian13` (OQ-5 confirmed it); a VM imported later by hand stays "Unknown" until the owner sets its family.

Future releases (Debian 14, Ubuntu 28.04) are new families, added the same way. Interim Ubuntu releases are never families, since fleet-cmdb supports LTS only.

### 2. One build at a time, every enabled family weekly

The weekly schedule queues one build per enabled family, Debian first. "Build now" is per family.

Builds run one at a time because `Runs::ImageBuildJob` gets a concurrency limit of one (Solid Queue's `limits_concurrency`, keyed `image_build`, lasting longer than a build and its test boot), not because of the `images.build` advisory lock: that lock only guards queueing. `Image.build!` refuses a second build for the same family, and queues one for another family, which waits; it is never skipped. Each family keeps its own version sequence (`ubuntu2604-2026-w49`).

*(Owner, 2026-12-25: Ubuntu has a Build now button on Images, and a Debian build may start while an Ubuntu one is running. UBI-TEMPLATE's spec has how it is built.)*

### 3. Ubuntu is installed by autoinstall, served like the preseed

`images/ubuntu2604/ubuntu2604.pkr.hcl` boots the live ISO in BIOS mode, like Debian. GRUB's boot line gets `autoinstall ds=nocloud;s=http://<preseed server>/<random>/`. The worker writes `user-data` and `meta-data` into a random folder on the existing `preseed` accessory (P3-BUILD), and removes them when the build ends; the worker's start-up sweep also removes any such folder left by a killed build. Hand builds use Packer's HTTP server, as for Debian.

The autoinstall pins the parts that make the image what fleet-cmdb assumes:

- **Kernel:** `kernel: package: linux-generic`, the GA kernel, never HWE (B2).
- **Storage:** a direct layout with no LVM and no swap (`swap: {size: 0}`, since Subiquity otherwise makes `/swap.img`), its single ext4 root last on the disk. This is the same layout as Debian's, so growing the disk still works.
- **Packages:** packages and security updates from the Ubuntu archive only (B3).
- **Installer:** no installer self-refresh, no geoip, and an identity whose password is a hash of the one-time build password.

The ISO's SHA-256 is read from `SHA256SUMS`. Its signature (`SHA256SUMS.gpg`) is checked against the Ubuntu CD image signing key, whose fingerprint is committed in the repository. Debian's check is HTTPS only; Ubuntu's checksum file is signed, so it is checked.

### 4. One hardening role, with the differences per distribution in its variables

`images/roles/harden` keeps its tasks and moves Debian specifics into `vars/Debian.yml` and `vars/Ubuntu.yml`, which it chooses by `ansible_facts['distribution']`. On Ubuntu the role also does the following.

**fleet-cmdb baseline (B1 to B10):**

- **Package sources.** Writes `/etc/apt/sources.list.d/ubuntu.sources` with suites `resolute resolute-updates resolute-security` and components `main restricted universe` only: no backports, no multiverse, no PPA (B3).
- **Unattended upgrades.** Configured for the `-security` pocket and the release pocket, which a security fix can need a package from (owner, 2026-12-25), with `Automatic-Reboot` false (B5).
- **needrestart.** Sets `$nrconf{restart} = 'l';` in `/etc/needrestart/conf.d/90-homelab.conf` (B6).
- **snapd.** Purges `snapd` and `lxd-installer`, and pins `snapd` at priority -10 so nothing brings it back (B7).
- **Ubuntu Pro.** Leaves the Pro client installed but unattached, so the agent can read "not attached" (B4); removing it would leave the fact unreadable. Turns off `apt_news` and `motd-news`.
- **AppArmor.** Leaves it on (B8).

**Other differences:**

- **Firewall.** Purges `ufw`, so nftables is the one firewall, as on Debian.
- **Unneeded services.** Purges `multipath-tools`, `open-iscsi` and the installer's leftovers.
- **Release upgrades.** Sets `Prompt=never` for release upgrades, because a VM upgraded in place leaves fleet-cmdb's profile (its decision 16).
- **Time.** Keeps chrony with NTS, Ubuntu's default, rather than adding `systemd-timesyncd`. Its egress (UDP 123 and TCP 4460 to the NTS servers Ubuntu's `/etc/chrony/sources.d` names, plus any bootstrap server it uses when the clock is too far off for TLS) is recorded by UBI-SPIKE and written down for the OPNsense allowances (OQ-13).

The role's README maps each task to the CIS Ubuntu Linux 26.04 LTS benchmark (v1.0.0, published) as well as Debian's, as references, in our own words: "CIS-aligned", never "compliant".

### 5. The image is generalized for clones the same way, plus Ubuntu's installer leftovers

`generalize.sh` checks `/etc/os-release` and also does the following on Ubuntu:

- **cloud-init leftovers** (names as measured, UBI-SPIKE, 2026-12-25). Removes the installer's cloud-init files, which would otherwise override `datasource_list: [VMware, None]`: `99-installer.cfg`, `00-subiquity-disable-cloudinit-networking.cfg` and `20-disable-cc-dpkg-grub.cfg`, which `cloud-init clean` takes away through the installer's own hook, and `curtin-preserve-sources.cfg`. Its setting stays, in our own `90-apt-sources.cfg` (`apt: preserve_sources_list: true`): without it, a first boot writes backports and multiverse back.
- **Networking.** Replaces the installer's netplan file with one that matches any `en*` interface by name with DHCP. The installer's file may name the build VM's MAC address, and then a clone would come up with no network.

`base.sh` and `generalize.sh` must work with Ubuntu's uutils and `sudo-rs` (`visudo -cf` is `visudo-rs`). UBI-SPIKE runs them on 26.04 before anything else is built on them.

### 6. Gates per family, with a baseline gate

The test boot runs for every family, with the same gates. It gains one more, **Baseline**, which the VM checks against its family's expected baseline:

- **Ubuntu:** the `os-release`, the kernel metapackage, the apt sources, no snapd, needrestart's mode, Pro unattached, AppArmor on, and unattended-upgrades on.
- **Debian:** its package sources only, against fleet-cmdb's `debian-13.yml`.

*(2026-12-27, UBI-GATES: it is on for Ubuntu. For Debian it is off, `baseline_gate: false`: its test VMs aren't compared, so its weekly builds are as they were. Once the check passes on an instance of its newest image, the flag is turned on.)*

A build that drifts from fleet-cmdb's baseline then fails before promotion, instead of being found as a deviation on the first real host.

### 7. The fleet agent per family, and fleet-cmdb's baseline file follows each image change

- **Enrollment waits for the agent.** Opting into the fleet agent is offered only on a family whose first supporting agent release is set and no newer than the release op-works pins (`tf-config/generated/fleet_agent.tfvars`, ADR 0013). *(Owner, 2026-12-17: no release is pinned any more. The install offers only the releases fleet-cmdb serves that are no older than the family's first supporting release, the latest by default; ADR 0008 as amended.)* Until fleet-cmdb ships its Ubuntu installer (its UB-AGENT-INSTALL, #381), Ubuntu VMs are requested without the agent, and the request page says why. *(It did in release 0.2.0, 2026-12-22, which is Ubuntu 26.04's first.)* The test boot's agent gate (the release downloads and its signature verifies) runs on every family regardless, since it installs nothing.
- **Baseline changes are paired.** fleet-cmdb's baseline files (`server/config/baselines/ubuntu-26.04.yml`, `debian-13.yml`) are its own. A pull request here that changes what an image's baseline covers links the matching fleet-cmdb pull request (fleet-cmdb's decision 14). CI asks for the link, or for "no baseline change", on pull requests that touch `images/`, `ansible/roles/` or `config/image_families.yml`.
- **Vendor repositories.** Docker's and PostgreSQL PGDG's are the only vendor repositories, on both families (fleet-cmdb's decision 13). Catalog roles keep to that list.

### 8. Services declare the families they support

A role's `meta/console.yml` gains `platforms: [debian13, ubuntu2604]`, which the catalog and `inventory.py` both check:

- A services change refuses a role that doesn't list the instance's family.
- The Change services form shows such a role as unavailable, with the reason.
- A role lists a family only once it has been run on a VM from it (the acceptance evidence).
- The docker role takes its repository from `ansible_facts['distribution']`.

### 9. One view across families

The console's pages show families side by side:

- **Images:** one list with a family column and filter, each family's default, last build and next build, and Build now per family.
- **Instances:** an OS column and filter.
- **Request:** an OS choice first, showing each family's default image, its age and its support end.
- **Instance page:** the OS, its image and its support end.

Nothing is preselected (OQ-14, answered 2026-12-08): the requester always picks the OS.

## Rejected

- **A second, separate image pipeline for Ubuntu.** It would mean two pages, two schedules and two promotion flows, and fleet-cmdb asked for one view.
- **Ubuntu's cloud images (`*-server-cloudimg-amd64.ova`) instead of building from the ISO.** They are prebuilt, so the ISO-to-image provenance that ADR 0005 records is lost. Canonical decides their package set, including snapd. Their disk layout differs from Debian's. Building from the ISO keeps one method for both families.
- **Ubuntu Pro on the images.** It would put a token in the image pipeline, and the free tier covers 5 machines. fleet-cmdb's decision 1 rejected it too. Amended 2026-12-08 by [ADR 0022](0022-ubuntu-pro-per-vm.md): the images stay unattached, but a VM may be attached to Pro (ESM only) after first boot.
- **HWE kernels.** They roll to each new series, and fleet-cmdb treats them as a deviation (its default 5).
- **Inferring the OS from the image path or name.** That breaks for hand-built VMs and renamed files. The family is stored.
- **Letting a resize or rebuild change the OS.** A VM's OS is fixed for its life. Moving an app to another OS means a new instance and a restore (FR-5.4).

## Consequences

- **Build time doubles each Sunday.** The Ubuntu ISO is about four times Debian's netinst, which needs room on the worker's volume and the datastore.
- **More dependencies to track.** Every image change may need a fleet-cmdb baseline pull request. Ubuntu VMs can't be enrolled in fleet-cmdb until its agent release supports them.
- **Ubuntu's universe packages get no free security fixes.** fleet-cmdb shows their flaws as Pro-only (its decision 6). The image keeps its universe packages to what first boot needs.
- **Adding the next release is mostly data:** a family row, a template and a vars file. That was the owner's aim when the first image was built Debian-only.
