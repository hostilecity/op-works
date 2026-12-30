# Phase 0 spike: build the image, deploy VMs from it, enroll agents

How to run #12, #13 and #14 by hand and collect the evidence that closes them and #16 (AC-0.1, AC-0.2). Everything here is disposable: the spike VMs live in the **platform** project and are removed at the end.

## 1. Build the template (#12)

```sh
cd images
cat > local.pkrvars.hcl <<'VARS'                  # ignored by git
vsphere_server   = "<vcenter or esxi address>"
vsphere_user     = "<user>"
vsphere_password = "<password>"
debian_version   = "<latest 13.x.y from cdimage.debian.org/cdimage/release/>"
build_password   = "<random; used only during the build>"
VARS
packer init .
packer validate -var-file=local.pkrvars.hcl -var image_version=check .
./build.sh
```

Watch the VM's console in the ESXi web UI for the first minute. If the installer stops on a question or the boot menu, note what it shows: that is the boot command or the preseed to fix. The build exports `images/output/<version>/<version>.ova` with a `.sha256` file beside it and deletes the build VM (a standalone ESXi host has no templates); `manifest.json` records the `ova_path`.

## 2. One VM, no agent (#13, AC-0.1)

In `tf-config/terraform.tfvars` (shared by every project):

```hcl
admin_ssh_public_keys = ["ssh-ed25519 AAAA... you@laptop"]
```

```sh
tf-config/bin/tf platform init
tf-config/bin/tf platform plan  -var spike_image_ovf=$PWD/images/output/<version>/<version>.ova   # 2 to add: spike-01 and its DNS record
tf-config/bin/tf platform apply -var spike_image_ovf=$PWD/images/output/<version>/<version>.ova
scp images/check-clone.sh engineer@spike-01-vm.hostilecity.net:
ssh engineer@spike-01-vm.hostilecity.net 'sudo sh check-clone.sh 60'
```

Every line should say `ok`, and the agent line `skip`. If the `engineer` login fails, cloud-init did not read guestinfo: open the VM's console and send `/var/log/cloud-init.log`.

## 3. Two VMs with agents (#14, AC-0.2)

Done in Phase 0 with first-boot enrollment. Since FLEET-AGENT-SERVICE the spike VMs no longer enroll at first boot (the cloud-init module has no token), so to repeat it, enroll each by hand after it boots, with Fleet Security's own steps (`docs/operations/install-agent.md`, "Install unattended"), or play `ansible/roles/fleet_agent` against it with a one-time token in `OP_WORKS_FLEET_TOKEN`:

1. Remove the first spike (`tf-config/bin/tf platform apply` with no `spike_image_ovf`), so both VMs boot fresh.
2. In `tf-config/terraform.tfvars`: `spike_names = ["spike-01", "spike-02"]`.
3. Apply, then run the check on both:

   ```sh
   tf-config/bin/tf platform apply -var spike_image_ovf=$PWD/images/output/<version>/<version>.ova
   for h in spike-01 spike-02; do scp images/check-clone.sh engineer@$h-vm.hostilecity.net: && ssh engineer@$h-vm.hostilecity.net 'sudo sh check-clone.sh 60'; done
   ```

4. In Fleet Security, **Fleet > Pre-register host** for each, enroll each as above, and check both hosts move from **Pending** to **Online**, with **different machine IDs**.

## 4. Record and clean up (#16)

- Paste the two `check-clone.sh` outputs and a screenshot of both hosts Online into #16, with the build time from step 1.
- Remove the spike VMs: `tf-config/bin/tf platform apply` (no `spike_image_ovf`), then delete the `spike_*` lines from `terraform.tfvars`, and retire both hosts in Fleet Security.
- Keep the OVA and its `.sha256` in `images/output/`; it is the first image Phase 3 will replace.
