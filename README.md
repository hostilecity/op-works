# OPS WORKS

## Homelab Cloud console (planned)

A Rails console, in [`console/`](console/README.md), that will turn the manual steps in this README into a self-service pipeline: VMs requested through pull requests, a weekly hardened image, a service catalog, backups with an offsite copy, and fleet agents enrolled on first boot. Phase 0 is done and Phase 1 has started. Start with [`docs/proposal.md`](docs/proposal.md); the requirements, decisions, mockups and backlog are in [`docs/`](docs/), and [`AGENTS.md`](AGENTS.md) describes how the work is run.

## Running Terraform

VMs live in one Terraform root per project, each with its own state (ADR 0010):

| Project | Root | VMs |
|---|---|---|
| homealert | `tf-config/projects/homealert/` | `security` |
| fleet | `tf-config/projects/fleet/` | `fleet`, `sandbox` |
| shadetree | `tf-config/projects/shadetree/` | `shadetree`, `stg-shadetree` |
| platform | `tf-config/projects/platform/` | `lb`, and the Phase 0 spike VMs when switched on |

Every VM is one file, `instance_<name>.tf`, calling the shared `tf-config/modules/vm/` (ADR 0004). There is no Terraform root in `tf-config/` itself any more: Shadetree's own email config moved to the Shadetree repository (#54).

- Authenticate with google cloud

```
gcloud auth login
```

- Variable values are split in two (ADR 0012). Non-secret values are committed: those every project shares in `tf-config/shared.tfvars`, such as `local_ovf_path`, the SSH public keys and the fleet agent settings, and a project's own in its `terraform.auto.tfvars`, such as `cloudflare_zone_id`. The console's plans read them from git. Credentials (vSphere, Cloudflare) stay in `tf-config/terraform.tfvars`, ignored by git. `tf-config/bin/tf` runs a project with both files:

```
tf-config/bin/tf fleet init          # again after adding or changing a module
tf-config/bin/tf fleet plan
tf-config/bin/tf fleet apply
```

Variables a project does not declare are warnings, not errors.

The single state was split per project once, in #53 (`split-state.sh`, removed afterwards; it is in the git history). Keep the backups from that run in `~/op-works-state-backups/` until you no longer need to roll back.

---

### ISO Management

New VMs will use the Packer template in [`images/`](images/README.md) instead of these manual steps (#12). The steps below remain for the existing VMs until they are rebuilt.

1. Download latest stable ISO here: https://www.debian.org/releases/

    - Example for [Debian 12.7](https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-12.7.0-amd64-netinst.iso)
    
2. Upload the ISO to the /images/ directory in datastore1

3. Manually provision a VM with the ISO:
    - complete installation
    - install ssh keys
    - disable password auth
    - configure sudo
    - configure hostname

4. Export OVF, NVRAM, and VMDK files 
5. Download VMware OVF Tool: https://developer.broadcom.com/tools/open-virtualization-format-ovf-tool/latest
6. Convert to OVA to be used with terraform
```
~ $ cd Downloads/VMwareOVFTool/
./ovftool ~/Downloads/vm01.ovf ~/Downloads/vm01.ova
```

---

### Resize a VM disk

Terraform only grows the *virtual* disk (`disk { size = ... }` in `tf-config/virtual_machines.tf`; vSphere can grow a disk but never shrink it). The partition and filesystem inside the guest stay the same size until you extend them, so a deploy can keep failing (e.g. `only 2977 MB free on /var/lib/docker`) after the apply.

1. Change `disk_gb` in the VM's `tf-config/projects/<project>/instance_<name>.tf`, open a PR, `tf-config/bin/tf <project> plan`, then apply.
2. Snapshot the VM in vSphere (step 4 edits the partition table of a live root disk).
3. On the VM, confirm the disk grew:
   ```
   lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS
   df -h /var/lib/docker
   ```
   If `sda` still shows the old size, rescan: `echo 1 | sudo tee /sys/class/block/sda/device/rescan`.
4. Grow the partition and filesystem. Which variant depends on `lsblk -f`:

   **A. Root is the last partition** (nothing after `sda1`):
   ```
   sudo apt-get install -y cloud-guest-utils   # provides growpart
   sudo growpart /dev/sda 1
   sudo resize2fs /dev/sda1
   ```

   **B. Swap sits after root** (Debian installer default: `sda1` root, `sda2` extended, `sda5` swap), so `growpart` can't extend root. Replace the swap partition with a swap file:
   ```
   free -h                                   # swap should be barely used; if not, stop
   sudo swapoff -a
   grep swap /etc/fstab && sudo sed -i '/swap/d' /etc/fstab
   sudo apt-get install -y parted cloud-guest-utils
   sudo parted /dev/sda rm 5                 # or: sudo sfdisk --delete /dev/sda 5 2
   sudo parted /dev/sda rm 2
   sudo growpart /dev/sda 1
   sudo resize2fs /dev/sda1
   sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
   sudo mkswap /swapfile && sudo swapon /swapfile
   echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
   cat /etc/initramfs-tools/conf.d/resume 2>/dev/null   # if it names the old swap UUID:
   sudo rm -f /etc/initramfs-tools/conf.d/resume && sudo update-initramfs -u
   ```
   Don't reboot until the last step is done.

   **C. LVM** (`lsblk` shows `lvm` under the partition):
   ```
   sudo growpart /dev/sda <partition number>
   sudo pvresize /dev/sda<partition number>
   sudo lvextend -r -l +100%FREE /dev/<vg>/<lv>
   ```
5. Check `df -h /var/lib/docker`, then re-run the deploy.

Notes:
- Nothing here stops containers or needs a reboot. The risks are memory pressure while swap is off (B; staging has 2 GB RAM, production 4 GB) and a bad partition edit, which the snapshot covers.
- Do staging (`stg-shadetree-vm`) first, confirm the app is healthy, then production in a quiet period.
- VMs that already went through B have a single root partition and a swap file, so future resizes are just variant A.
- Remove the vSphere snapshot afterwards; snapshots slow the VM and hold datastore space.

---

### Install Docker

```
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags docker --ask-become-pass
```

### Install Postgres

```
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags postgres-container --ask-become-pass
```


### Setup database
```
HOMEALERT_DB_PASSWORD=yourpassword CMDB_DB_PASSWORD=yourpassword ansible-playbook ansible/playbook.yml -i ansible/hosts --tags postgres-container --ask-become-pass
```

To configure only the Fleet database:
```
CMDB_DB_PASSWORD=yourpassword ansible-playbook ansible/playbook.yml -i ansible/hosts --limit fleet --tags postgres-container --ask-become-pass
```

To configure only the Shadetree databases (production and staging use separate passwords):
```
SHADETREE_DB_PASSWORD=yourpassword SHADETREE_STAGING_DB_PASSWORD=yourpassword ansible-playbook ansible/playbook.yml -i ansible/hosts --limit shadetree --tags postgres-container --ask-become-pass
```

Use `--limit shadetree_staging` or `--limit shadetree_production` to target one environment.

### Shadetree and Kamal

Shadetree deploys with Kamal (Shadetree ADR 0029): kamal-proxy takes ports 80 and 443 on the VM, serves the Cloudflare Origin CA certificate for the tunnel, and starts each release beside the old one. The app runs on a Docker network called `kamal`, so op-works does two things for the `shadetree` hosts (both from `ansible/group_vars/shadetree.yml`, no other project is affected):

- creates the network `kamal` with a fixed subnet, `172.30.5.0/24`, before Kamal can create it with one of its own (a subnet it picks would not match the app's `TRUSTED_PROXIES`); and
- joins the `postgres` container to it, beside `postgres_net`, so the app reaches it as `postgres`. `--tags postgres-container` does both; the playbook stops if `kamal` already exists with another subnet.

Joining a network recreates the container, so the database restarts for a few seconds. Do staging first, check the app, then production in a quiet period:

```
SHADETREE_STAGING_DB_PASSWORD=yourpassword ansible-playbook ansible/playbook.yml -i ansible/hosts --limit shadetree_staging --tags postgres-container --ask-become-pass
SHADETREE_DB_PASSWORD=yourpassword ansible-playbook ansible/playbook.yml -i ansible/hosts --limit shadetree_production --tags postgres-container --ask-become-pass
```

Shadetree's restore drill creates scratch databases, so its role must be `LOGIN CREATEDB`; the playbook's `createuser` does not grant that, so run `ALTER ROLE shadetree CREATEDB` once on each VM (Shadetree's `docs/runbooks/operations.md`, "The `kamal` network (op-works)"). The playbook now also creates the `_cable` databases Shadetree uses (four per environment).

In the Shadetree repository's GitHub environments, set `TRUSTED_PROXIES` to `172.30.5.0/24` and delete the `DB_NETWORK` variable. The first Kamal deploy then replaces the old container, with a short outage (Shadetree's runbook). Cloudflare's tunnel keeps its origin `https://<vm>:443`; its TLS server name must be the VM's name (`ORIGIN_HOST`), which the Origin CA certificate covers. Shadetree runs two app containers during a deploy: production has 4 GB for that, staging 2 GB.

---

### Shadetree email (moved)

Shadetree's SES sending, Email Routing, the support-email Worker and their getshadetree.com DNS records moved to the Shadetree repository's `infra/` directory (its ADR 0026; op-works ADR 0010, #54). Their setup docs are in Shadetree's `infra/README.md`. op-works keeps only the Shadetree VMs (`tf-config/projects/shadetree/`).

