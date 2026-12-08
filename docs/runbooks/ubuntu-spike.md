# Ubuntu 26.04 spike (UBI-SPIKE, #163)

Building hardened Ubuntu 26.04 images (ADR 0020) needs facts only a real build on this ESXi host can give: the boot line, what the installer leaves behind, the guest ID the host accepts (OQ-11), where `minisign` comes from (OQ-12), and the time servers chrony uses (OQ-13). You run this once by hand. It takes about an hour and changes nothing else: the template is in `images/spike-ubuntu2604/`, outside what the console builds.

Its findings also feed fleet-cmdb's spike (#379) and its op-works image hand-off (#404).

## What you need

- **The tools:** Packer 1.10 or newer, Ansible, `gpg`, and `curl` on a machine that can reach the ESXi host.
- **A path from the build VM back to your machine on TCP 8811.** The build VM runs on **Protected Network** and fetches its autoinstall from Packer's HTTP server on your machine, port 8811. If your machine isn't on protected, OPNsense needs that path open for the hour. Its address is the `{{ .HTTPIP }}` Packer prints.
- **Egress from protected:** the build VM needs `archive.ubuntu.com` and `security.ubuntu.com` on 80 and 443.
- **An ESXi account** with VM rights: the console's VM account, or `root` for the spike.

## 1. Verify the ISO's checksum

```sh
cd images/spike-ubuntu2604
curl -fsSLO https://releases.ubuntu.com/26.04/SHA256SUMS
curl -fsSLO https://releases.ubuntu.com/26.04/SHA256SUMS.gpg
gpg --keyserver hkps://keyserver.ubuntu.com --recv-keys 843938DF228D22F7B3742BC0D94AA3F0EFE21092
gpg --verify SHA256SUMS.gpg SHA256SUMS      # must say "Good signature from Ubuntu CD Image Automatic Signing Key (2012)"
grep live-server-amd64.iso SHA256SUMS        # note the highest point release and its SHA-256
```

Compare the key's fingerprint with Ubuntu's own "How to verify your Ubuntu download" page before trusting it. Record it in the issue: UBI-TEMPLATE commits it.

## 2. Build

```sh
cat > spike.pkrvars.hcl <<'VARS'    # ignored by git
vsphere_server = "esxi.hostilecity.net"
vsphere_user   = "<user>"
ubuntu_version = "26.04.1"
iso_checksum   = "<sha256 from step 1>"
VARS
read -rs PKR_VAR_vsphere_password && export PKR_VAR_vsphere_password   # not left in shell history
export PKR_VAR_build_password="$(openssl rand -hex 16)"
packer init .
packer build -on-error=abort -var-file=spike.pkrvars.hcl .
```

`-on-error=abort` keeps the VM if something fails, so you can look at its console. Remove it by hand afterwards.

While it runs, open the VM's console in the ESXi Host Client and note:

- **The boot line.** Does GRUB's console accept the `linux … autoinstall 'ds=nocloud;s=…'` line, and are the 3-second waits enough?
- **The installer's progress.** It should run without asking anything. If it stops at a question, record the question.
- **Packer's SSH.** Packer should keep failing to sign in during the install, because the installer's own SSH has no `packer` user, and connect only after the installed system boots. Record whether it ever connects too early.
- **The hardening role** is skipped by default. Its failures stop the build, so run it on a second build with `-var run_harden=true` once the findings are in hand, and copy its failures; UBI-HARDEN fixes them.
- **The certificate.** Hand builds skip the ESXi certificate check by default (`insecure_connection`), as Debian's do. Set it false if your machine trusts the host's certificate.

If the host refuses `ubuntu64Guest` (OQ-11), the build fails at "Creating virtual machine" with the reason. Record it, then try `-var guest_id=otherLinux64Guest`.

## 3. The findings

The build downloads `spike-findings.tgz` as soon as the installed system is up, before `base.sh` changes anything (it replaces chrony with timesyncd and upgrades the kernel). Unpack it, and record each file's content in the issue:

| File | What it answers |
|---|---|
| `leftovers.txt` | The installer's cloud-init and netplan files (do they pin the build VM's MAC?), and whether `/swap.img` exists |
| `sources.txt` | The apt sources: are `-backports` and `multiverse` there? |
| `universe.txt` | Which component `minisign`, `age` and `jq` come from (OQ-12) |
| `kernel.txt` | `linux-generic` or `linux-virtual`, and no HWE (fleet-cmdb's B2) |
| `pro.txt` | The Pro client's paths and status (not attached) |
| `needrestart.txt` | needrestart's files (fleet-cmdb's B6) |
| `chrony.txt` | Every NTS server and any bootstrap server, for the OPNsense allowances (OQ-13) |
| `snaps.txt` | Which snaps the installer seeded |
| `tools.txt` | `sudo-rs` and uutils versions |

Also record any step of `base.sh` or `generalize.sh` that failed or warned under `sudo-rs` (`visudo -cf`) or uutils.

## 4. Deploy a clone and check it

```sh
cd ../../tf-config/test-boot
export TF_VAR_vsphere_server=esxi.hostilecity.net TF_VAR_vsphere_user='<user>' TF_VAR_cloudflare_api_token=unused
read -rs TF_VAR_vsphere_password && export TF_VAR_vsphere_password
terraform init
terraform apply -var name=ubuntu-spike-clone -var image_ovf="$PWD/../../images/spike-ubuntu2604/output/ubuntu2604-spike/ubuntu2604-spike.ova" \
  -var disk_gb=30 -var 'admin_ssh_public_keys=["ssh-ed25519 AAAA... you"]'
```

Use local state only, and never commit it. test-boot checks the ESXi certificate (`allow_unverified_ssl = false`), so your machine must trust it. SSH in as `engineer`, copy `images/check-clone.sh` over, and run `sudo sh check-clone.sh 30`. Expect it to count two partitions on `sda`: Ubuntu's direct layout puts a small `bios_grub` partition first, while Debian's has one. Record that as a known difference, not a failure. Then record:

- **Network:** does it come up on `ens192`?
- **cloud-init:** does `cloud-init query ds` say VMware, and are guestinfo values redacted?
- **Disk:** does the root grow to about 30 GB?
- **Identity:** are `/etc/machine-id` and the SSH host keys new, and is the `packer` user gone?
- **Status:** `cloud-init status --long` should say `done`; `degraded done` comes with its warnings, so copy them.
- **Time:** `chronyc -N sources` and `chronyc authdata` show whether NTS works from protected.

Then run `terraform destroy` with the same `-var`s.

## 5. Report and clean up

- **#163:** post everything in steps 2 to 4.
- **fleet-cmdb #379:** post the kernel metapackage, the Pro and needrestart paths, and the snaps.
- **Clean up:** delete the OVA in `output/`, the findings archive, `spike.pkrvars.hcl`, and any VM `-on-error=abort` left behind.
