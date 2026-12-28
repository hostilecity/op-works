# Images

Packer builds the images that new VMs are deployed from (P0-IMAGE-LAYOUT, #12; [ADR 0005](../docs/decisions/0005-weekly-image-from-iso.md)). This page is about Debian 13's unless it says otherwise; [Ubuntu 26.04](#ubuntu-2604-ubi-template) has its own section. They replace the manual "ISO Management" steps in the top-level README for new VMs. Existing VMs keep their OVF until they are rebuilt.

## What the image is

- Debian 13 netinst, installed unattended from `http/preseed.cfg.pkrtpl`. The ISO is checked against Debian's `SHA256SUMS` before use.
- **Disk:** one ext4 root partition, last on the disk, no swap partition. cloud-init grows the partition and filesystem to whatever size Terraform gives the clone, so growing a disk is one number in `tf-config/instance_<name>.tf`. First boot makes a swap file (#13).
- **No identity:** empty `/etc/machine-id`, no SSH host keys, cloud-init state cleaned. Each VM generates its own on first boot.
- **No accounts:** root is locked. The Packer build user is deleted on each VM's first boot. People's accounts and keys come from cloud-init user data (#13). The image holds one sudoers rule, passwordless sudo for the admin user by name (`admin_user`), which exists once cloud-init creates it.
- **cloud-init:** reads metadata and user data from VMware guestinfo (`files/99-homelab.cfg`); network config is left to the installer's DHCP setup.
- **Hardened** by the CIS-aligned role in `roles/harden` (P3-HARDEN, FR-3.4), which Packer runs through its Ansible provisioner: key-only SSH with no root login, daily security updates, a default-deny nftables firewall that opens only SSH and the ports services declare, auditd, and a minimal package set. Its README maps each task to a CIS benchmark area, as a reference only.

## Build

The homelab is a standalone ESXi host, with no vCenter. The `vsphere-iso` builder works against it with `host` set and no `cluster`, but only with the vSphere plugin **below 2.2.0**, which the template pins: 2.2.0 and later log in to vCenter's REST API and fail with `failed to login to REST API: 400 Bad Request`. Use the ESXi `root` account (or a local ESXi user with VM and datastore rights). The build defaults to `datacenter = "ha-datacenter"` (the fixed name on a standalone host) and `guest_id = "debian11_64Guest"` (this ESXi refuses `debian12_64Guest` with "A specified parameter was not correct: configSpec.guestId").

Needs Packer 1.10 or newer, Ansible (`ansible-playbook`, for the hardening role) and network access from the build machine to vSphere and from the build VM back to the build machine (Packer serves the preseed over HTTP). The build VM joins **Protected Network** by default, beside the console's preseed server; for a hand build, the build machine must be on protected or reachable from it, or pass `-var network="Public Network"` (and a path back from public). The build VM itself needs `deb.debian.org` on port 80 (the installer's mirror and its `debian-security`, set in the preseed) and NTP for clock setup; a blocked Debian host stalls the installer at "Configuring apt" until Packer's 30-minute IP wait times out. The build uses IPv4 only (`ipv6.disable=1` for the installer, `Acquire::ForceIPv4` until `generalize.sh`), because Protected Network hands out IPv6 addresses with no route out; `generalize.sh` removes both from the image. Because the installer saw no IPv6, clones get only router-advertisement (SLAAC) IPv6 addresses, with no DHCPv6; `check-clone.sh` checks IPv6 isn't disabled at boot.

```sh
cd images
cat > local.pkrvars.hcl <<'VARS'   # ignored by git
vsphere_server   = "<vcenter or esxi address>"
vsphere_user     = "<user>"
vsphere_password = "<password>"
debian_version   = "13.2.0"          # latest point release on cdimage.debian.org/cdimage/release/
build_password   = "<random, used only during the build>"
VARS
packer init .
packer validate -var-file=local.pkrvars.hcl -var image_version=check .
./build.sh                       # fixes the version once, then runs packer build
```

The result is one file, `images/output/<version>/<version>.ova` (ignored by git), with `<version>.ova.sha256` beside it, where `<version>` is `debian13-<UTC date and time>` (set once by `build.sh`; override with `IMAGE_VERSION=...`). `build.sh` refuses a version that already exists. The build VM is deleted afterwards (`destroy = true`): a standalone ESXi host has no templates or cloning, so new VMs are deployed from the OVA with Terraform's `ovf_deploy`, like the existing ones. No ovftool step is needed: Packer exports a plain OVF, and the build packs the descriptor, manifest and disk into the OVA with `tar` (an OVA is a ustar archive in that order). `manifest.json` records what was built, including `ova_path`, and `packages.txt` beside the OVA lists the installed packages.

**Keeping images.** Treat each OVA as immutable: never edit or re-export one under the same version. Keep the current one and the one before it; a VM keeps running after its OVA is deleted, but redeploying it then needs a newer image. Check a copy with `shasum -a 256 -c <version>.ova.sha256`.

## Weekly builds in the console (P3-BUILD)

The console's worker runs this template every Sunday at 03:00 UTC, and on demand from Images → Build now (`Runs::ImageBuildJob`, ADR 0005). It runs `images/` at main's current commit and sets the variables a hand build leaves at their defaults:

- `debian_version` and `iso_checksum`: the latest Debian 13 point release and its netinst ISO's SHA-256, read from Debian's `SHA256SUMS` over HTTPS. Packer checks the downloaded ISO against it before uploading it, so a mismatch stops the build before anything is installed.
- `insecure_connection = false`: the ESXi host's certificate is checked against the vSphere integration's pin (or the system's CAs).
- `admin_user`: the Instance access user from Settings, given passwordless sudo in the image (`roles/harden/tasks/sudo.yml`). Unset, `engineer`.
- `preseed_url`: the build VM fetches its preseed from the console host's preseed server (the `preseed` Kamal accessory at `IMAGE_BUILD_HTTP`) instead of Packer's own HTTP server, so the worker publishes no port. The preseed holds only a crypt hash of the build user's password, on hand builds too (`bcrypt` in the template).
- `network`: only when `IMAGE_BUILD_NETWORK` is set, for builds in a tenant of their own (`docs/runbooks/image-tenant.md`). The worker then checks that network first, from a throwaway VM `check-<image version>` made from an image it has.
- `output_root`: the worker's volume, `/rails/storage/images`, so the OVA is `/rails/storage/images/<version>/<version>.ova`.
- `image_version`: `debian13-<ISO year>-w<ISO week>`, with `-2`, `-3`… for more builds in one week.

The passwords (vSphere's and the build user's) reach Packer through its environment only, and are masked in the run's log. A committed `*.auto.pkrvars.hcl` in `images/` fails the build, because it would outrank that environment.

The console records the build's facts on its Images page: the Debian release, the ISO and its SHA-256, the template commit, the OVA and its SHA-256 (checked again after packing), the package list (`packages.txt`, taken before `generalize.sh`), and the fleet agent release pinned in `tf-config/shared.tfvars`.

**Each family builds its own way** (`Runs::ImageSource`), in `console/config/image_families.yml`'s order. An ISO is cached per family, and `free_needed_gb` is what its build needs free on the worker's volume. For Ubuntu 26.04 the worker takes the newest point release from `https://releases.ubuntu.com/26.04/SHA256SUMS`, once `gpgv` finds it signed by the key in `keys/ubuntu-cdimage.gpg`: "Ubuntu CD Image Automatic Signing Key (2012)", `8439 38DF 228D 22F7 B374 2BC0 D94A A3F0 EFE2 1092`, as [Ubuntu publishes it](https://ubuntu.com/tutorials/how-to-verify-ubuntu). Its installer reads a folder from the preseed server, `<32 hex>/user-data` and `meta-data`.

**A worker stopped mid-build** (killed, or the host went down) leaves its build VM on the host, named after the image version (`debian13-<year>-w<week>`). Delete it in the ESXi host client. The console fails that build's image, and removes its partial output when the worker starts again.

**The test boot** (P3-GATES, ADR 0014): after the build, the worker makes a throwaway VM, `test-<image version>`, from the OVA with `tf-config/test-boot`, reads the gates it reports through guestinfo, and destroys it. That includes the baseline gate (UBI-GATES): `check-baseline.py` compares the VM with `baselines/<family>.yml`, a copy of fleet-security's baseline, and `baseline_gate` in `console/config/image_families.yml` says whether a difference fails the build. Neither file is in an image. A worker stopped during the test, or the network check, leaves that VM: delete it in the ESXi host client too. A build whose test VM couldn't be destroyed fails, saying so.

## Ubuntu 26.04 (UBI-TEMPLATE)

`ubuntu2604/` has the template and its autoinstall. It has a folder of its own because Packer builds every template in the folder it runs in. The scripts, `files/`, `harden.yml` and the hardening role are the ones Debian's image uses. What differs:

- **Installer:** the live server ISO, answered by `ubuntu2604/http/user-data.pkrtpl`. 4 GB of memory and a 15 GB disk.
- **Disk:** GPT, so GRUB has a 1 MB partition of its own before the root.
- **First boot:** `scripts/wait-first-boot.sh` waits for it to end before `base.sh`.
- **Clock:** chrony over NTS, Ubuntu's own, not `systemd-timesyncd`.
- **apt:** `90-apt-sources.cfg` keeps a clone's first boot from writing Ubuntu's default sources over the image's. User data with an `apt:` block must repeat its `preserve_sources_list: true`.
- **Network:** `generalize.sh` writes `/etc/netplan/01-homelab.yaml`, DHCP on any `en*` card.
- **Test boot:** the worker also checks that the host can't read the VM's user data any more.

The family is on since 2026-12-27: it builds every Sunday after Debian's, one at a time, and needs 12 GB free on the worker's volume. A build from before the baseline check can't be promoted. A family that is off (`enabled: false`) is left out of Sunday's schedule and builds only with **Build now**, when no other family's build is queued or running; it leaves the others' room free too.

[docs/runbooks/ubuntu-image.md](../docs/runbooks/ubuntu-image.md) is for the first one. The Ubuntu spike workflow installs from this template in a VM and fails when the image isn't right (`spike-ubuntu2604/ci.py`, `WANTED`).

`ansible/tests/test_image_scripts.py` holds the shared scripts to what they do on Debian, command by command.

## Check a VM from the image (for #16)

Follow `docs/runbooks/phase-0-spike.md`: it deploys spike VMs from the OVA in the platform project and runs `check-clone.sh` on them, which checks the disk layout and size, the swap file, the machine ID and SSH keys, the build user, cloud-init and the guestinfo redaction. The fleet agent is no longer installed at first boot: the console's Ansible run installs it as a service (FLEET-AGENT-SERVICE), and its role checks it.

## Open points

- `guest_id` is `debian11_64Guest` because this ESXi version has no Debian 12 or 13 guest ID; it only affects vSphere's defaults for the VM, not what runs in it.
- BIOS firmware for now, to match the existing VMs and keep the boot command simple. UEFI is a later change.
- `unattended-upgrades` is installed but configured in P3-HARDEN.
