# Move the console's VM into the platform tenant (ACCESS-SEGMENTS)

The console moves every other VM into its tenant from the VM's Settings tab. Its own VM is different: the worker that would apply the move runs on it. The in-place change cuts that VM off from ESXi, OPNsense, GitHub and the state bucket in the middle of `terraform apply`, before Terraform can save state, and the restart ends the run. So the owner decided (2026-12-12, ADR 0021 section 4) that it moves **by hand, last, with this runbook**. The console's Settings tab refuses the move and links here.

The steps are the ones the console runs for any other VM, done from another machine:

1. Change the instance file in a pull request.
2. Plan and apply it with `tf-config/bin/tf`.
3. Restart the VM.
4. Check its new address, then plan and apply its DNS record.
5. Check that the worker still reaches ESXi, OPNsense, GitHub and the state bucket.

**Timing:** about an hour, most of it preparation. The console is down for 5–10 minutes, from the apply to the restart.

## Before you start

- **The console is last.** Every other VM, lb included, is already in its tenant, so the worker has nothing left to reach on a legacy /24. Image builds and test boots also run on the legacy protected /24. They reach the preseed server on the console without crossing OPNsense only while the console is there too. So either an `images` tenant exists for them, or step 8 adds a grant from the protected /24 to the preseed port.
- **ACCESS-SEGMENTS parts 3 and 4 are merged,** so grants and egress come from tenants. The platform tenant is **ready**, with room for one more VM.
- **`instance_console.tf` is in the generated form.** It was converted in the conversion pull request (#231), and a plan of platform has run since. Step 4 stops with "not in the generated form on main yet" otherwise.
- **The console's guest takes its address from DHCP.** On the console VM, `ip -4 addr show` should list its address as `dynamic`, and `/etc/network/interfaces` (or its netplan or systemd-networkd file) should say `dhcp`. If it's static, switch it to DHCP and reboot before the window, while it's still on the protected /24. A Kea reservation for it on the protected /24 (from the DHCP move) keeps the same address there; it doesn't follow it into the tenant, and is what rollback comes back to. Note it in OPNsense, **Services → Kea DHCPv4 → Reservations**.
- **A machine other than the console** with:
  - a checkout of op-works and Terraform;
  - the credentials you use for `tf-config/bin/tf`: `tf-config/terraform.tfvars` (vSphere, Cloudflare, OPNsense) and the state bucket's;
  - a way to reach ESXi, OPNsense and the console, such as the VPN or the home LAN.

  Don't use the console VM or a shell inside its containers for any Terraform step.
- **Your way into ESXi's host client,** for the restart and the console window. The console's own pages are unreachable for part of the move.

## Prepare (the console still on its legacy /24)

### 1. Let the platform tenant reach what the worker needs

From a tenant, OPNsense blocks every private range except what grants and egress allow, and passes only HTTP and HTTPS to the internet (ADR 0021 section 5). The tenant's baseline already covers DNS to OPNsense on the tenant's gateway and time; it covers nothing else unless `tenant_baseline` in `networks.auto.tfvars` lists it (it's empty today). GitHub and the state bucket are HTTPS on the internet, so they need nothing. Everything below does:

| What the worker reaches | Where | Port |
|---|---|---|
| ESXi's API (Terraform, guest restarts, image builds) | ESXi's management address | 443/TCP |
| OPNsense's API (the network project, aliases, assignments) | the address the OPNsense integration uses | 443/TCP |
| fleet-cmdb's operator API (pre-registering and retiring hosts) | fleet-cmdb's private agent name, its address | 443/TCP |
| Alert mail | `SMTP_ADDRESS` | its port, often 587/TCP |
| Image builds: Packer's SSH into each build VM (`images/*.pkr.hcl`, `communicator = "ssh"`) | the protected /24, where build VMs boot | 22/TCP |

Image builds: either make an `images` tenant first and point builds at it (ADR 0021 section 4, proposed), or give the platform tenant egress to the protected /24 on 22 as below. The builds' preseed fetch back to the console is step 8's grant.

1. In OPNsense (**Firewall → Aliases**), make aliases for these, for example `homelab_mgmt` (ESXi and OPNsense), `fleet_cmdb_api`, `smtp_relay` and, for builds, `legacy_protected` (`10.27.0.0/24`). Don't start their names with `opw_`. Check that OPNsense's GUI listens on the address you put in `homelab_mgmt` (**System → Settings → Administration → Listen interfaces**: "All", or one that includes that address's interface), since it's now reached across interfaces.
2. In the console, press **Sync now** on any instance's Access card.
3. Open **lb's Access tab**: lb is already in the platform tenant. Under **Allow egress to**, add each alias with its port and TCP, with a reason such as "the console's worker, after its move". Approve and apply each. Each becomes a rule **for the whole platform tenant** on its interface, from the tenant's alias (part 4, #230): lb can reach ESXi, OPNsense, fleet-cmdb, the relay and the protected /24 too, since OPNsense can't tell VMs on one VLAN apart. The egress is held in lb's file, and the console's card lists it as the tenant's, linked to lb's Access tab where it's stopped. (Check these labels against part 4 as built.)

### 2. Let the worker SSH into tenants from its new place

In `tf-config/projects/network/networks.auto.tfvars`, add the platform tenant to `tenant_management` beside `legacy_protected`. Its interface is the tenant's `optN` and its net is its /28, both on legacy tenant platform's root's page:

```
tenant_management = {
  legacy_protected = { interface = "lan", net = "10.27.0.0/24" }
  platform         = { interface = "optN", net = "10.27.192.X/28" }
}
```

Open a pull request and merge it once Infra CI passes. Then, from the other machine on main:

```
tf-config/bin/tf network plan -out=mgmt.tfplan
tf-config/bin/tf network apply mgmt.tfplan
```

The plan should add only the SSH rules from the platform tenant on each tenant's interface. Drop `legacy_protected` later, once the runner has moved too.

### 3. Back up

- Dump the console's database with `pg_dump` in its PostgreSQL container, and copy the file off the VM. If `console` has a backup policy, **Check backups now** on its Backups tab should also show a recent backup.
- Take a snapshot of the `console` VM in ESXi's host client (**Actions → Snapshots → Take snapshot**). Leave "Snapshot the virtual machine's memory" off.

### 4. Write the instance file

The console renders the file, so it stays in the generated form. On the console VM, run:

```
docker exec -i $(docker ps -qf label=role=web | head -1) bin/rails runner '
  vm = Instance.current.find_by!(tenant: "legacy/platform", name: "console")
  values = ChangeRequest.generated_values(vm) or abort "instance_console.tf is not in the generated form on main yet"
  print Generated::InstanceFile.new(tenant: "legacy/platform", **values.merge("network" => "tenant").symbolize_keys).content' > instance_console.tf
```

Copy `instance_console.tf` to your checkout as `tf-config/projects/platform/instance_console.tf`, on a new branch. In `git diff`, the module body must change in one line only: `network_id` going from `module.placement.network_ids.protected` to `module.placement.tenant_network_id`. The header lines change too: the checksum always, and the notice's wording if the file was written with an older one. Open a pull request, and **don't merge it yet**.

## Move (the console down)

### 5. Stop the worker

Wait until the console's **Runs** page shows nothing running, and start nothing new. On the console VM, stop the worker:

```
docker stop $(docker ps -qf label=role=worker)
```

Note the container's name for step 10. The web role keeps answering until the restart.

### 6. Plan, merge, apply

From the other machine:

1. Merge the pull request from step 4.
2. Pull main.
3. Run `tf-config/bin/tf platform plan -out=move.tfplan`. The plan must show **1 to change, 0 to add, 0 to destroy**: `module.console.vsphere_virtual_machine.this` (its address since VM-ONE-SHAPE) updated in place, with only `network_interface[0].network_id` changing. Anything else, especially a replace or any `disk` change, means stop: revert the pull request and find out why.
4. Run `tf-config/bin/tf platform apply move.tfplan`.

The VM's network card is now on the tenant's port group, but the guest still holds its old address, so it's cut off until the restart.

### 7. Restart and check its address

1. In ESXi's host client, open `console` and choose **Actions → Guest OS → Restart**. Use **Power → Reset** only if guest tools don't answer.
2. Wait for the summary to show an IP address in the tenant's DHCP range. The console runs Docker, so the summary may show a Docker bridge's address (172.16.0.0/12, such as `172.18.0.1`) instead: look at the VM's full address list (**Networking**), not only the first. Step 8's plan never takes a bridge's address for the record (VM-GUEST-ADDRESS). The range: the block's address plus 2 to plus 14 (for `10.27.192.0/28`, `10.27.192.2` to `10.27.192.14`). OPNsense's **Services → Kea DHCPv4 → Leases** lists it too.
3. No address after a few minutes means one of these:
   - The guest has a static address. Fix it in the VM's console.
   - The uplink doesn't carry the tenant's VLAN.
   - Kea doesn't serve `t_platform`.

### 8. Point its DNS record at the new address

From the other machine:

```
tf-config/bin/tf platform plan -target=module.console.cloudflare_record.this -out=dns.tfplan
tf-config/bin/tf platform apply dns.tfplan
```

The plan must change only that record, from the old address to the new one. Then:

1. Flush the old answer from OPNsense's resolver, which lb and the tenants use: on OPNsense's shell, `unbound-control -c /var/unbound/unbound.conf flush console-vm.<platform's zone>`, or restart Unbound in **Services → Unbound DNS → General**.
2. On lb, check the name: `dig +short console-vm.<platform's zone>` must give the new address.
3. If the tunnel still fails to reach the console, restart cloudflared on lb (`sudo systemctl restart cloudflared`, or its container), since it may hold the old address.

Don't wait out the record's hour (owner, 2026-12-12). OPNsense's host alias follows within it, and the grants to the console follow with the alias.

If image builds still run on the legacy protected /24, add the grant they need now. On the console's Access tab, expose the preseed port and grant it from network `protected`.

## Check (the console back)

### 9. Update what holds the old address

- The GitHub `console` environment's variables:
  - `DEPLOY_HOST` and `DEPLOY_KNOWN_HOSTS`, if they name the address.
  - `IMAGE_BUILD_HTTP`: the new address and the same port. Deploy once afterwards, so the preseed accessory listens there.
  - `TRUSTED_PROXIES` needs nothing: it names lb, not the console.
- The tunnel's origin (`ORIGIN_HOST`), if it names the address rather than a name.
- The console's host in fleet-cmdb, if fleet-cmdb shows the old address after the agent's next report.
- `known_hosts` on any machine that reaches the console by address.

### 10. Start the worker and check what it reaches

1. Start the worker with `docker start <the container from step 5>`, or redeploy.
2. In the console, go to **Settings → Integrations** and press **Test** on each of these. Each must pass from the new address:
   - **ESXi host**
   - **ESXi host networking**
   - **OPNsense**
   - **GitHub**
   - **State bucket**
   - **Backup bucket**, if set up
3. Press **Refresh** on Instances. Legacy tenant platform's plan must end "No changes." That shows the worker cloned from GitHub, read state from the bucket, and refreshed ESXi and Cloudflare. The console's Settings tab now says "In tenant platform", and its header reads "Tenant platform".
4. Press **Check now** on any instance with services. That shows the worker reaches a tenant over SSH.
5. In **Settings → Integrations**, also press **Test** on **fleet-cmdb** and **Instance access (SSH)**.
6. Send a test alert mail from the worker, which alone holds the SMTP password, and check it arrives:
   ```
   docker exec $(docker ps -qf label=role=worker | head -1) bin/rails runner 'p Alerts.deliver(subject: "Test after the console moved", body: "SMTP works from the platform tenant.")'
   ```
   It prints `true` once the mail is sent.
7. Start an image build with **Build now** on **Images**. Its run must reach the build VM over SSH and serve the preseed, and its test boot must pass.
8. On the console's **Access** tab, if it has egress of its own, make its next change. That writes its access file as the tenant's (part 4, #230: the card shows "Network: tenant platform"). The console opens that change itself only for the moves it applies. (Check this against part 4 as built.)

**If any check in steps 2 to 7 fails** and adding the egress it lacks (step 1) doesn't fix it within the window, roll back.

Delete the snapshot from step 3 once everything has run normally for a day.

## Rollback

You can roll back at any point after step 6, and do when step 10's checks fail. Use the other machine.

1. Revert the step 4 pull request on GitHub and merge the revert. `network_id` is back to `module.placement.network_ids.protected`.
2. On main, run `tf-config/bin/tf platform plan -out=back.tfplan`. It must again show only `network_interface[0].network_id` changing; any `disk` change, or anything else, means stop. Then run `tf-config/bin/tf platform apply back.tfplan`.
3. Restart the guest from ESXi's host client, as in step 7. It gets an address on the protected /24 again; Kea's reservation from the DHCP move, if you kept it, gives back the old one.
4. Point the DNS record back with the targeted plan and apply from step 8, and check it with `dig`.
5. Put back any variable you changed in step 9, then start the worker and test the integrations as in step 10.

If the VM itself is broken, revert to the snapshot from step 3 in ESXi's host client. Then do steps 1, 2 and 4 so that Terraform's state and the DNS record match the VM again. A snapshot taken before the apply also predates any database writes since then; the step 3 backup is the record of those.
