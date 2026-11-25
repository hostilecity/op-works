# Images

Packer builds the Debian 13 image that new VMs are deployed from (P0-IMAGE-LAYOUT, #12; [ADR 0005](../docs/decisions/0005-weekly-image-from-iso.md)). It replaces the manual "ISO Management" steps in the top-level README for new VMs. Existing VMs keep their OVF until they are rebuilt.

## What the image is

- Debian 13 netinst, installed unattended from `http/preseed.cfg.pkrtpl`. The ISO is checked against Debian's `SHA256SUMS` before use.
- **Disk:** one ext4 root partition, last on the disk, no swap partition. cloud-init grows the partition and filesystem to whatever size Terraform gives the clone, so growing a disk is one number in `tf-config/instance_<name>.tf`. First boot makes a swap file (#13).
- **No identity:** empty `/etc/machine-id`, no SSH host keys, cloud-init state cleaned. Each VM generates its own on first boot.
- **No accounts:** root is locked. The Packer build user is deleted on each VM's first boot. People's accounts and keys come from cloud-init user data (#13).
- **cloud-init:** reads metadata and user data from VMware guestinfo (`files/99-homelab.cfg`); network config is left to the installer's DHCP setup.
- Key-only SSH, no root login. The rest of the CIS-aligned baseline is P3-HARDEN.

## Build

The homelab is a standalone ESXi host, with no vCenter. The `vsphere-iso` builder works against it with `host` set and no `cluster`, but only with the vSphere plugin **below 2.2.0**, which the template pins: 2.2.0 and later log in to vCenter's REST API and fail with `failed to login to REST API: 400 Bad Request`. Use the ESXi `root` account (or a local ESXi user with VM and datastore rights). The build defaults to `datacenter = "ha-datacenter"` (the fixed name on a standalone host) and `guest_id = "debian11_64Guest"` (this ESXi refuses `debian12_64Guest` with "A specified parameter was not correct: configSpec.guestId").

Needs Packer 1.10 or newer and network access from the build machine to vSphere and from the build VM back to the build machine (Packer serves the preseed over HTTP).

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

The result is one file, `images/output/<version>/<version>.ova` (ignored by git), with `<version>.ova.sha256` beside it, where `<version>` is `debian13-<UTC date and time>` (set once by `build.sh`; override with `IMAGE_VERSION=...`). `build.sh` refuses a version that already exists. The build VM is deleted afterwards (`destroy = true`): a standalone ESXi host has no templates or cloning, so new VMs are deployed from the OVA with Terraform's `ovf_deploy`, like the existing ones. No ovftool step is needed: Packer exports a plain OVF, and the build packs the descriptor, manifest and disk into the OVA with `tar` (an OVA is a ustar archive in that order). `manifest.json` records what was built, including `ova_path`.

**Keeping images.** Treat each OVA as immutable: never edit or re-export one under the same version. Keep the current one and the one before it; a VM keeps running after its OVA is deleted, but redeploying it then needs a newer image. Check a copy with `shasum -a 256 -c <version>.ova.sha256`.

## Check a VM from the image (for #16)

Follow `docs/runbooks/phase-0-spike.md`: it deploys spike VMs from the OVA in the platform project and runs `check-clone.sh` on them, which checks the disk layout and size, the swap file, the machine ID and SSH keys, the build user, cloud-init, the guestinfo redaction and, when enrolled, the fleet agent.

## Open points

- `guest_id` is `debian11_64Guest` because this ESXi version has no Debian 12 or 13 guest ID; it only affects vSphere's defaults for the VM, not what runs in it.
- BIOS firmware for now, to match the existing VMs and keep the boot command simple. UEFI is a later change.
- `unattended-upgrades` is installed but configured in P3-HARDEN.
