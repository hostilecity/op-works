# Tenant spike: prove a VLAN per project by hand (ACCESS-SEGMENTS-SPIKE, #176)

This runbook answers what is left of OQ-15 before ACCESS-SEGMENTS (#177) is built: can this ESXi host and OPNsense give each project its own VLAN and /28, made by Terraform and OPNsense's API, with Kea beside ISC, isolated by OPNsense? The steps follow `docs/backlog/specs/access-segments-spike.md`. Each step says what to record; the findings go on #176, then into ADR 0021 and the ACCESS-SEGMENTS spec.

The kit is `tf-config/test-tenants/`: three throwaway roots with local state on your machine, never the state bucket and never run by the console. There is no vCenter: Terraform's `vsphere` provider talks to the standalone ESXi host directly, as every project root already does, with the host's built-in datacenter (`dc-01` in `modules/placement`).

| Root | Makes | Runs as |
|---|---|---|
| `host/` | Port groups `t_scratch1` (VLAN 2701) and `t_scratch2` (VLAN 2702) on vSwitch0 | `op-works-net` (only `Host.Config.Network`) |
| `firewall/` | VLAN devices on `igb1`, then Kea subnets and the spike's rules | The spike's OPNsense API key |
| `vms/` | Scratch VMs `spike-a1`, `spike-b1` and `spike-m1` | The VM account the projects use |

Two scripts sit beside the roots. `opnsense-api.sh` makes the calls the pinned provider doesn't cover: interface assignment and Kea's own settings. It saves every answer under `spike-out/` (ignored by git), and passes the key to curl on stdin, so it never shows in the process list. `check.sh` runs step 8's reachability checks.

The scratch tenants take `10.27.192.0/28` (gateway `.1`) and `10.27.192.16/28` (gateway `.17`), and VLANs 2701 and 2702. These come from the reserved blocks the spike proposes for ADR 0021: VLAN IDs 2701–2799 and addresses `10.27.192.0/20` for protected tenants, clear of hand-made networks such as the cameras (VLAN 70, `10.27.70.0/24`) and wifi (VLAN 140, `10.27.140.0/24`).

## Known before starting (owner, 2026-12-11)

- **Uplink path (step 2):** vSwitch0's only uplink, `vmnic0`, reaches OPNsense's `igb1` (Protected Network's NIC) through the Cisco CBS250 switch at `10.27.0.254`: ESXi on GE8, OPNsense on GE10. The same switch carries the cameras (VLAN 70) and wifi (VLAN 140) to `igb1`. A tenant's port group tags its VLAN on vSwitch0, the switch passes it, and its VLAN device sits on `igb1`.
- **The switch only passes VLANs it's told to.** With VLANs 101 and 102, a1's DHCP requests never reached OPNsense. The fix is to allow the whole protected tenant range once: GE8 is a trunk with native VLAN 1 and 2701–2799 tagged, and GE10 carries 70, 140 and 2701–2799. The console never changes the switch.
- **Public and private** (vSwitch1, `vmnic1` to `igb2`; vSwitch2, `vmnic2` to `igb3`) don't appear in the switch's MAC table, so they're probably cabled directly. Confirm, and record.
- **Network cleanup:** the bridge between Protected Network and WAN was removed (2026-12-11), so the ISP router's IPv6 advertisements no longer reach these networks.
- **OPNsense** is 26.7.7. OPNsense 26.7 added the assignment API (`interfaces/assignment/add_item`, `set_item`, `del_item`, `reconfigure`). Whether it also sets an interface's address is one of the things to record.

## Before you start

- **Reaching OPNsense and the VMs:** run from a machine on the VPN, so you reach OPNsense at `https://10.27.0.1` and, through the console VM, the scratch VMs.
- **A spike API key:** in OPNsense, make a user `op-works-spike` with no shell or GUI login. Give it the smallest privileges that let the steps work, starting with:
  - Interfaces: Assignments
  - Interfaces: VLAN
  - Services: Kea DHCP
  - Firewall: Rules
  - Firewall: Aliases

  Make an API key for it. If a call answers 403, add the privilege it needs and **record which one**. That list is step 1's finding.
- **Credentials:** put them in the environment, never in a file in the repository:
  ```sh
  export OPNSENSE_URL=https://10.27.0.1 OPNSENSE_API_KEY=… OPNSENSE_API_SECRET=…
  export TF_VAR_opnsense_url=$OPNSENSE_URL TF_VAR_opnsense_api_key=$OPNSENSE_API_KEY TF_VAR_opnsense_api_secret=$OPNSENSE_API_SECRET
  ```
  `OPNSENSE_CA=/path/to/ca.pem` points curl at OPNsense's CA if the system doesn't trust it.
- **A config backup first:** System → Configuration → Backups → Download, so any step can be undone.
- **A quiet window, and console access:** run steps 4, 5 and 9 when a short drop on Protected Network won't matter, with OPNsense's own console (VGA or serial) at hand. Adding a VLAN to `igb1` or removing one can reset the NIC for a few seconds. `vmnic0` is vSwitch0's only uplink, so the console VM, the ESXi host client and lb's tunnel would blip with it. And nobody has yet checked whether the assignment API's `reconfigure` re-applies every interface, WAN and the VPN included.
- **One shell per root, with its variables in a file.** Each root reads its settings from a `spike.auto.tfvars` beside it (ignored by git) and its credentials from `TF_VAR_*` exported in that root's own shell, so a later apply or destroy never quietly drops a variable. A firewall apply without `assigned`, for one, would delete every Kea subnet and rule mid-spike.
- **Image and keys:** a local copy of the current image's OVA, and your SSH public key, for the scratch VMs.

## 1. The assignment API's privilege

```sh
cd tf-config/test-tenants
./opnsense-api.sh assignment-model
```

**Record:** the privileges the key needed, and the fields an assignment has (`spike-out/assignment-model.json`).

## 2. Uplink path

Known (above). **Record:** the VLAN IDs used (2701, 2702), that the switch's GE8 and GE10 carry 2701–2799 tagged, and that vSwitch0's MTU and `igb1`'s are both 1500.

## 3. Port groups, as `op-works-net`

In its own shell:

```sh
cd tf-config/test-tenants/host
export TF_VAR_vsphere_server=… TF_VAR_vsphere_user=op-works-net TF_VAR_vsphere_password=…
terraform init && terraform apply
```

**Record:**
- The ESXi host client shows `t_scratch1` and `t_scratch2` on vSwitch0, with the VLAN IDs, and promiscuous mode, MAC changes and forged transmits all set to reject.
- The legacy port groups are unchanged.
- The VM account still has no `Host.Config.*`: its check in Settings → Integrations still passes.

## 4. VLAN devices

In a shell with the `TF_VAR_opnsense_*` exports from "Before you start":

```sh
cd tf-config/test-tenants/firewall
echo 'protected_interface = "lan"' > spike.auto.tfvars   # Protected Network's Identifier in Interfaces → Assignments
terraform init && terraform apply
``` **Record:**
- The devices made, and their names. OPNsense names API-made devices `vlan01`, `vlan02` and so on, not `vlan0.<tag>`, and the provider leaves `vlan_devices` empty, so read them from Interfaces → Devices → VLAN, with their tags.
- Whether `igb1` reset when they were added (`dmesg | grep igb1` on OPNsense), and whether the console VM noticed.

## 5. Assign: one by the API, one by hand

1. **By the API:**
   ```sh
   cd ..
   ./opnsense-api.sh assign <device with tag 2701> t_scratch1 10.27.192.1/28
   ```
   If `add_item` refuses the fields, edit them in `opnsense-api.sh` to the ones `assignment-model` listed, and run it again. If the API assigns the interface but won't set its address, set the address in the GUI. **Record** that: it decides whether the worker needs a verified hand step.
2. **By hand:** in Interfaces → Assignments, assign the device with tag 2702 as `t_scratch2`, enabled, static IPv4 `10.27.192.17/28`. **Time it.**
3. **Read both back:**
   ```sh
   ./opnsense-api.sh assignments
   ```

**Record:**
- The identifier each got (`optN`).
- Whether the API set the address.
- The request and answer (`spike-out/assign-t_scratch1*`).
- How long the hand assignment took.
- That the API shows the hand-made one with its address.
- Whether `reconfigure` touched other interfaces: in particular, whether the VPN or WAN dropped.

## 6. Kea beside ISC

Add the identifiers step 5 found to `firewall/spike.auto.tfvars`, so every later apply keeps them:

```sh
cd tf-config/test-tenants/firewall
echo 'assigned = { t_scratch1 = "<opt of t_scratch1>", t_scratch2 = "<opt of t_scratch2>" }' >> spike.auto.tfvars   # e.g. opt6, opt5
terraform apply
cd .. && ./opnsense-api.sh kea-enable <opt of t_scratch1> <opt of t_scratch2>
```

This adds Kea's subnets and the spike's rules (step 8). Then it turns Kea on for the two scratch interfaces only; ISC keeps serving the legacy ones.

If NAT is set to manual under Firewall → NAT → Outbound, add an outbound rule for `10.27.192.0/27`. Automatic and hybrid cover the new interfaces themselves.

**Record:**
- Kea's status after the change (`spike-out/kea-status.json`).
- That both services run: Lobby → Dashboard → Services shows both ISC DHCPv4 and Kea DHCPv4.
- That a legacy VM still renews its lease. On the console VM: `sudo networkctl renew ens192` (or `sudo dhclient -r ens192 && sudo dhclient ens192`), then check its address is unchanged.
- Kea's "add firewall rules automatically" setting (on by default): the kit adds no DHCP rule, so the scratch VMs get leases only through it.
- Unbound's listen interfaces (All, or including both scratch interfaces) and its access control: the DNS rule needs Unbound to answer on the scratch gateways.

If ISC and Kea can't run side by side, write down the steps to move the legacy interfaces to Kea instead, and stop here.

## 7. Scratch VMs, and moving one by editing it

In a third shell, with the VM account's credentials:

```sh
cd tf-config/test-tenants/vms
export TF_VAR_vsphere_server=… TF_VAR_vsphere_user=<VM account> TF_VAR_vsphere_password=…
cat > spike.auto.tfvars <<'TFVARS'
image_ovf             = "/path/to/image.ova"
admin_ssh_public_keys = ["ssh-ed25519 …"]
TFVARS
terraform init && terraform apply
```

`spike-a1` lands on `t_scratch1` and `spike-b1` on `t_scratch2`. `spike-m1` starts on Protected Network. Now move it, as a project's VM would move into its tenant:

```sh
echo 'm1_network = "t_scratch1"' >> spike.auto.tfvars
terraform plan    # record: update in place, or replace?
terraform apply
terraform output addresses
```

Reboot `spike-m1` if its address doesn't change on its own.

**Record:**
- Whether the plan was an in-place update.
- Whether the new address (in `10.27.192.0/28`) arrives without a reboot, or only after one.

The scratch VMs have no DNS records. In the build, the record follows on a second apply, once ESXi reports the new address (ADR 0021).

## 8. Isolation

From `tf-config/test-tenants`, with the addresses `terraform output addresses` gave:

```sh
JUMP=engineer@console-vm.hostilecity.net ./check.sh <a1> <m1> <b1>
```

Then add the grant (`grant_target` defaults to `10.27.192.2`; set it to a1's address if a1 got another) and check again:

```sh
cd firewall && echo 'grant_b_to_a = true' >> spike.auto.tfvars && terraform apply && cd ..
JUMP=engineer@console-vm.hostilecity.net ./check.sh <a1> <m1> <b1> granted
./opnsense-api.sh leases
```

`check.sh` first checks that every VM answers over SSH, and stops if one doesn't: otherwise every "can't reach" would pass for the wrong reason. It expects:
- `a1` and `m1` reach each other: they're in the same tenant, so the traffic never touches OPNsense.
- `b1` can't reach `a1` until the grant, and then reaches only `a1`.
- `a1` can't reach `b1`.
- All three resolve DNS and reach `deb.debian.org`.
- None of them reach the ESXi host client.
- None has an IPv6 route.

**Record:**
- `check.sh`'s output, both runs.
- The leases Kea handed out: addresses inside each /28, gateway `.1` or `.17`.

**The /28 limit:** each /28 has 13 usable addresses besides the gateway, and the pools hand out 12 of them (`.2–.14`, `.18–.30`). Record whether Kea refuses a 13th client, or say if you'd rather widen the pool to the full 13.

## 9. Remove, in this order

Order matters: OPNsense refuses to delete a VLAN device that's still assigned, and an interface Kea or a rule still uses may refuse to be unassigned.

1. **The scratch VMs:** in the `vms` shell, `terraform destroy`.
2. **Kea's subnets and the rules, keeping the VLAN devices:** in the `firewall` shell, `terraform apply -var 'assigned={}'`.
3. **Kea off:** from `tf-config/test-tenants`, `./opnsense-api.sh kea-disable`. This sets Kea back to disabled and listening nowhere, as before the spike (`spike-out/kea-before.json` shows what it was).
4. **The assignments:** `./opnsense-api.sh unassign <id>` for each, with the id as `spike-out/assignments.json` names the item. Or remove them by hand in Interfaces → Assignments.
5. **The VLAN devices:** in the `firewall` shell, `terraform destroy`.
6. **The port groups:** in the `host` shell, `terraform destroy`.

Then delete the `op-works-spike` API key and each root's `spike.auto.tfvars`. Check that Interfaces → Assignments, Interfaces → Devices → VLAN and ESXi's port groups are back to what they were.

**Record:** the removal order that worked, the id form `del_item` takes (an identifier like `opt5`, or a UUID), and any step OPNsense refused.

## Edge cases to note

- **MTU:** if anything is lost on the VLANs (large transfers stall), check the MTU on `igb1` and the VLAN devices.
- **A 500 from `add_item`:** OPNsense 26.7.9 has a known failure when no PPP device exists (opnsense/core#11222). It shouldn't affect 26.7.7, but record the answer if `add_item` returns 500.
