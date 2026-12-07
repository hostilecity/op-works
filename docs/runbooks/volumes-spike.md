# Volumes spike (VOLUMES-SPIKE, OQ-10)

Persistent volumes (ADR 0017) need `hashicorp/vsphere` to create a standalone virtual disk on this ESXi host, attach it beside an OVF-deployed VM, grow it, and keep it when the VM is replaced or destroyed. Nobody has tried that on standalone ESXi (no vCenter), so you run this once by hand before VOLUME-DISKS is built. It takes about 30 minutes and changes nothing else.

The root is `tf-config/test-volumes/`. It uses local state on your machine, never the state bucket. Run it from a machine that can reach the ESXi host, with Terraform 1.17 and a copy of the current image's OVA.

## Setup

```
cd tf-config/test-volumes
cat > spike.auto.tfvars <<'VARS'
admin_ssh_public_keys = ["ssh-ed25519 AAAA... you"]
image_ovf             = "/path/to/op-works-<version>.ova"
VARS
export TF_VAR_vsphere_server=rack.hostilecity.local TF_VAR_vsphere_user=<user> TF_VAR_vsphere_password=<password>
terraform init
```

Don't commit `spike.auto.tfvars` or the state (`*.tfstate` is gitignored).

## Steps

Keep each plan's output; paste them into the VOLUMES-SPIKE issue.

1. **Create.** Run `terraform apply`, then SSH to the address it prints and run the following:
   ```
   lsblk -o NAME,SIZE,SERIAL      # the 5 GB disk, with a serial (disk.EnableUUID)
   ls -l /dev/disk/by-id/          # a stable wwn-/scsi- name for it
   sudo mkfs.ext4 -L opw-data /dev/sdb && sudo mkdir -p /srv/data && sudo mount LABEL=opw-data /srv/data
   echo kept | sudo tee /srv/data/proof
   ```
2. **Replace the VM.** Run `terraform apply -var generation=2`. The plan should replace `vsphere_virtual_machine.spike` only, and leave `vsphere_virtual_disk.data` alone. After the apply, SSH in (the host key changed: `ssh-keygen -R <address>`), then `sudo mount LABEL=opw-data /srv/data && cat /srv/data/proof` should print `kept`.
3. **Grow.** Run `terraform apply -var generation=2 -var volume_gb=8`. On the VM, `lsblk` should show 8 GB without a reboot (`echo 1 | sudo tee /sys/class/block/sdb/device/rescan` if not), and `sudo resize2fs /dev/sdb` should grow the filesystem online.
4. **Destroy the VM alone.** Run `terraform destroy -target=vsphere_virtual_machine.spike -var generation=2 -var volume_gb=8`. In the ESXi host client, Storage → datastore1 → Browse → `volumes/spike/` should still hold `data.vmdk`.
5. **Clean up.** Remove `prevent_destroy` from `main.tf` (locally, don't commit it), run `terraform destroy`, and check that `volumes/spike/` is gone.

## Record

In the issue, answer each of these:
- Did each step do what it says?
- Did the OVF deploy accept the second `disk` block, or did the first apply need the disk attached in a second apply?
- Which `datacenter` value did `vsphere_virtual_disk` take: `dc-01`, or `ha-datacenter` (the name a bare ESXi host uses)?
- After step 2, was the disk still at unit 1, and was the same `/dev/disk/by-id` name stable?

If a step fails, paste the error. VOLUME-DISKS then starts from the fallback written in ADR 0017, for example a `govc` step the worker runs.
