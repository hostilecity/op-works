# Console setup: what the owner configures

The steps the console's features need from you, in the order they become useful. Each section says which feature needs it. Settings pages are under **Settings** in the console. Saving a credential needs your second factor.

## Services (Phase 4)

The console checks and applies Ansible roles on VMs over SSH from its worker.

1. **Make the worker a key.** On any machine, run `ssh-keygen -t ed25519 -N '' -C homelab-console-worker -f console-worker`. Keep the private key only long enough to paste it in step 2, then delete both files.
2. **Settings → Integrations → VM access (SSH).**
   - **User:** the admin user cloud-init creates (`admin_user` in `tf-config/shared.tfvars`, `engineer` today).
   - **Private key:** the contents of `console-worker`.

   Save, and the test shows the public key.
3. **Put the public key on the VMs.**
   - **New VMs:** add the key to `admin_ssh_public_keys` in `tf-config/shared.tfvars` through a pull request.
   - **VMs that exist already:** append the key to `~engineer/.ssh/authorized_keys` on each one, for example with `ssh-copy-id -f -i console-worker.pub engineer@<vm>`.
4. **Settings → Service secrets.** Set each name the page lists as "Not set", such as `SHADETREE_DB_PASSWORD`, to the value the service uses today. Values must be 8 characters or more, on one line. They're sealed to the worker and never shown again.
5. **Check.** On an instance with services, press **Check now**. The run should end "In sync" or "Drifted". "Drifted" means Ansible would change something, and nothing was changed.

**Host keys.** The worker trusts each VM's SSH host key the first time it connects, and refuses a different key later. If a VM is created again under the same name, forget its old key in the worker container:

```
docker exec -it $(docker ps -qf label=role=worker | head -1) ssh-keygen -R <name>-vm.hostilecity.net -f storage/ssh/known_hosts
```

## Network access policies (ACCESS-POLICIES)

The console writes OPNsense rules through Terraform's network project (ADR 0016). It owns only its own `opw_` aliases and `opw <name> ...` rules.

1. **Settings → Integrations → OPNsense:** the firewall's address, the certificate fingerprint if it's self-signed, and an API `key:secret`. The key's user should hold only the privileges the hint lists. The test reads filter, alias and NAT, and is refused the system and firmware APIs.
2. **Tell the console which interface each network is on.**
   - In OPNsense, **Interfaces → Assignments** shows each subnet's identifier (`lan`, `opt1`, ...).
   - Put them in `tf-config/projects/network/networks.auto.tfvars` through a pull request:
     ```
     network_interfaces = {
       public    = "opt1"
       protected = "lan"
       private   = "opt2"
     }
     wan_interface = "wan"
     ```
   - Until a network is listed here, any plan that uses it fails with a message saying so.
3. **Rule order.** The console's rules have sequence 5000, after your own. If OPNsense blocks traffic between networks with a rule of yours, keep that rule's sequence above 5000, or the console's grants never match. Port forwards (internet grants) need OPNsense 26.1 or later.
4. **Use it.** An instance's page now has an **Access** card. "Expose ports" names a port or range. "Grant access" allows an instance, a whole network, or the internet (a port forward on a WAN port). Each opens a pull request of the network project, which you approve on its page. Retiring an instance opens the removal of its access file beside the retire.
5. **Check.** After the first applied grant, OPNsense lists aliases named `opw_<instance>` and rules described `opw <instance> grant ...` under **Firewall → Automation → Filter**. A hand-made rule is unchanged after any number of applies (AC-6.2).
