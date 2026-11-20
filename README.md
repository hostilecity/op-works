# OPS WORKS

## Running Terraform

- Authenticate with google cloud

```
gcloud auth login
```

- Initialize backend

```
terraform -chdir=tf-config init
```

- Apply config

```
terraform -chdir=tf-config apply
```

---

### ISO Management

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
