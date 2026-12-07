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
