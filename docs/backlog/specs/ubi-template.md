# UBI-TEMPLATE: the Ubuntu 26.04 Packer template and its build

Implementation details for the GitHub issue with this key. Requirements: FR-8.1, FR-8.2, FR-3.1. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md). Starts from UBI-SPIKE's findings.

## Scope

- **`images/ubuntu2604/ubuntu2604.pkr.hcl`**, in a folder of its own: Packer reads every template in the folder it runs in, and two that declare the same variables clash. It has the same variables where they mean the same thing, so the worker sets both the same way: `image_version`, `os_version`, `iso_checksum`, `output_root`, `insecure_connection`, `preseed_url`, `build_password`. Its outputs are the same too:
  - `<version>.ova` and its SHA-256;
  - `manifest.json`;
  - `packages.txt`, taken before generalizing.
- **`images/ubuntu2604/http/user-data.pkrtpl`** (and an empty `meta-data`):
  - `version: 1`, locale `en_US.UTF-8`, keyboard `us`, timezone `UTC`;
  - `refresh-installer: update: no`;
  - `apt: geoip: false`, with mirrors `archive.ubuntu.com` and `security.ubuntu.com` only, and `fallback: abort`;
  - `kernel: package: linux-generic`;
  - `storage`: a direct GPT layout with `bios_grub`, then one ext4 root on the rest of the disk, no LVM, and `swap: {size: 0}` (Subiquity's direct layout otherwise creates `/swap.img`);
  - `identity`: user `packer`, hostname `ubuntu2604`, the build password's crypt hash (the form UBI-SPIKE found accepted);
  - `ssh: install-server: true, allow-pw: true` (the build only; `base.sh` turns password logins off);
  - `updates: security`;
  - `late-commands` from UBI-SPIKE.
- **The boot command** from UBI-SPIKE: GRUB's console, `autoinstall`, `systemd.mask=open-vm-tools.service systemd.mask=ssh.service systemd.mask=ssh.socket`, and `'ds=nocloud;s=<url>/'` in single quotes, all before the `---`.
- **Waits.** `ip_wait_timeout` and `ssh_timeout` are 60 minutes. `wait-first-boot.sh` runs before `base.sh`: Packer can sign in while the first boot is still at work, and `cloud-init status --wait` alone returns at once when the status is `disabled`.
- **The preseed server serves a folder for Ubuntu.** The worker writes `<32 hex>/user-data` and `<32 hex>/meta-data` into the `console_preseed` volume and passes `preseed_url = http://<IMAGE_BUILD_HTTP>/<32 hex>/`. The template's validation accepts a folder URL ending in `/` for Ubuntu and the `.cfg` file for Debian. Both are removed when the build ends, whatever happened (the same `ensure` as Debian's file). `ImageBuildJob.sweep!`, which runs at worker start, also removes any `[0-9a-f]{32}/` folder when no build is running, since `user-data` holds the build password's hash and a killed worker skips `ensure`.
- **`ImageBuildJob`'s Ubuntu strategy:**
  - **ISO lookup.** Reads `https://releases.ubuntu.com/26.04/SHA256SUMS` and `SHA256SUMS.gpg`, and verifies the signature with `gpgv` against `images/keys/ubuntu-cdimage.gpg`. That keyring is committed, with its fingerprint in the README, and is checked against Ubuntu's published fingerprint when it is added. Takes the highest `ubuntu-26.04(.N)?-live-server-amd64.iso` line, refuses any other release, and records the point release (`26.04.1`).
  - **Packer variables.** Passes `os_version` and `iso_checksum`. The template makes the ISO's URL from `os_version`, as Debian's does.
  - **ISO cache, per family.** Packer's cache moves to `storage/packer-cache/<family>/`, each with its own version marker (today one `.debian-version` file). `prune_iso_cache` empties only that family's folder when its version changes, so alternating builds never delete each other's ISO. (Not under `storage/images/`: `sweep!` deletes every folder there that isn't a built image.)
  - **Free space per family.** `FREE_NEEDED_GB` (8 GB, sized for Debian's netinst) becomes a per-family value in `config/image_families.yml`: about 12 GB for Ubuntu, for a 2.7 GB ISO, the build's disk and two OVAs.
- **`base.sh` and `generalize.sh`** become shared scripts that branch on `/etc/os-release` (`ID=debian` or `ubuntu`):
  - **On Ubuntu, `base.sh`** doesn't install `systemd-timesyncd` (chrony stays; OQ-13), and does install `minisign` even from universe (OQ-12). It writes `/etc/cloud/cloud.cfg.d/90-apt-sources.cfg` (`apt: preserve_sources_list: true`), or a clone's first boot brings the default sources back.
  - **On Ubuntu, `generalize.sh`** also:
    - removes what `cloud-init clean` leaves of the installer's: its hook in `/etc/cloud/clean.d`, and `curtin-preserve-sources.cfg`, which `90-apt-sources.cfg` replaces;
    - after that `clean`, whose hook deletes the installer's netplan file, writes `/etc/netplan/01-homelab.yaml`, which matches `en*` by name with DHCP v4;
    - sets `/etc/hostname` to `localhost`.

    snapd and its leftovers are the hardening role's (UBI-HARDEN).

  Both scripts use only commands whose behaviour UBI-SPIKE checked under uutils and `sudo-rs`.

## Built so far

The console's part, on its own: the signed ISO lookup, a folder per build on the preseed server and its sweep, the ISO cache and the free space per family (`Runs::ImageSource`, `Runs::ImageBuildJob`). Then the template, its scripts and its part of the test boot:

- The worker runs Packer in the folder of the family's `template`, `images/` for Debian and `images/ubuntu2604/` for Ubuntu.
- The test boot is given the family's guest ID, and Ubuntu's two archives for the network check. For Ubuntu the worker also reads `guestinfo.userdata` on the host after the first boot, and fails the image's cloud-init gate when it wasn't written over. Debian's test boot is as it was.
- CI installs from this template in a VM (`images/spike-ubuntu2604/ci.py http`) and fails when the image isn't right. No build on the ESXi host has been made yet ([runbook](../../runbooks/ubuntu-image.md)).

**A first build while the family is off.** The owner approved two things on 2026-12-25: Ubuntu's Build now button on Images, and that a Debian build may start while an Ubuntu one is running. The rest is how it is built. `enabled` alone decided both whether a family may be built and whether Sunday builds it:

- `ImageFamilies::BUILDS` has `ubuntu`, and Build now works for every family in it, on or off. The schedule and the alerts stay with `enabled`.
- Nothing can be made from an image of a family that is off: `Image#promote!` refuses it, and requests and Rebuild take only `Image.offered`.
- Its build has a queue key of its own. It waits for a weekly family's build, and theirs never waits for it. It starts only with room on the worker's volume for one of theirs too, and cleans up only its own family's old images. This changes ADR 0020 section 2's one build at a time, for a family that is off alone.
- Before it records an image, it checks that main has the template, the autoinstall, the signing key and the script it runs first.

## Edge cases

- **A new point release** (26.04.2, expected in February 2027) changes the ISO's name and brings HWE kernels to the ISO. The lookup takes the newest point release; the autoinstall still pins `linux-generic`, so the image stays on the GA kernel (fleet-cmdb's B2). The baseline gate (UBI-GATES) catches it if it doesn't.
- **SHA256SUMS lists several point releases** (26.04 and 26.04.1 side by side). Take the highest. A file with no 26.04 server ISO stops the build with "no Ubuntu 26.04 live-server ISO in SHA256SUMS".
- **A signature that fails to verify** stops the build before downloading the ISO, with the key's fingerprint and gpgv's message in the log. A keyring that is missing or expired does too.
- **An old point release's ISO moves** off `releases.ubuntu.com`. Cached ISOs aren't re-downloaded; a missing one is fetched again only when it is the newest.
- **Size.** The ISO is about 2.7 GB, against Debian's netinst of about 700 MB. Before downloading, the worker checks its volume against the family's free-space value and refuses with the free space it found. The datastore copy Packer uploads stays in `packer_cache`: Packer removes only a CD it made itself. Each point release leaves 2.7 GB, which somebody deletes, and somebody looks for about 40 GB free before the first build ([runbook](../../runbooks/ubuntu-image.md)).
- **Packer reaching the live session.** Its SSH must not reach the installer's SSH. The `systemd.mask=` words keep that and VMware's tools from starting there.
- **Archive reachability.** The build VM reaches the archive. If OPNsense blocks `archive.ubuntu.com`, the install fails with `fallback: abort`. Packer sees only that no address came, so after an hour the run says to check that the network reaches the two archives.
- **No Pro token, ever.** The template and the job refuse a `pro attach` anywhere (a test greps for it).
- **The build password** reaches the autoinstall only as a crypt hash. The plain password goes to Packer's environment, masked, as for Debian.

## Test notes

- Specs: the SHA256SUMS parser (several point releases, none, other releases, a bad signature, an expired key), the cleanup of the preseed folder (normal end, and `sweep!` after a killed build), per-family cache pruning that leaves the other family's ISO, and the per-family Packer arguments.
- Infra CI runs `packer validate` on both templates.
- A recorded homelab build in the pull request.
