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
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags docker --limit manager,workers
```

### Install Postgres

```
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags postgres --limit database
```

### Install Nginx

```
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags nginx --limit loadbalancer
```

### Managing application secrets

```
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags secrets --limit manager
```

### Deploy docker stack

```
ansible-playbook ansible/playbook.yml -i ansible/hosts --tags deploy --limit manager -e "app_name=photo_vault app_env=production"
```

### Configure docker swarm

> on the manager node
```
docker swarm init
```

> on the worker nodes
```
docker swarm join ...
```

### Configure container registry

> on the manager node
```
docker service create --name registry -p 5000:5000 registry:2
```

### Configure photo vault

> on the manager node
```
docker service create --name photo-vault -p 3000:3000 --replicas=5 registry.hostilecity.net/v2/photo-vault
```

### Set the dns records to point to the load balancer

- Configure Certbot for private FQDNs

```
sudo apt install snapd
sudo snap install --classic certbot
sudo ln -s /snap/bin/certbot /usr/bin/certbot
sudo certbot certonly -d registry.hostilecity.net --manual --preferred-challenges dns
```

- Verify SSL works

```
$ curl https://registry.hostilecity.net/v2/
{}
```

### Routing mesh fix (request load balancing between nodes was not working)

[More info](https://serverfault.com/questions/1132580/what-does-sudo-ethtool-k-interface-tx-checksum-ip-generic-off-do-exactly-s#answer-1134444)

```
interface=ens192
sudo ethtool -K $interface tx-checksum-ip-generic off
```


### Setup database for photo vault
```

createuser -P photo_usr
createdb photo_vault_staging --owner=photo_usr
createdb photo_vault_production --owner=photo_usr

```