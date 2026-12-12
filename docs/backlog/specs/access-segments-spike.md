# ACCESS-SEGMENTS-SPIKE: prove a tenant VLAN by hand (OQ-15)

Implementation details for the GitHub issue with this key. Requirements: FR-6.7. Decision: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md). Answers what is left of OQ-15. Like VOLUMES-SPIKE and UBI-SPIKE, a hand experiment whose findings go into ADR 0021 and the ACCESS-SEGMENTS spec.

Known (owner, 2026-12-08): OPNsense is a separate box running 26.7.7; its interfaces use ISC DHCP; a separate ESXi account `op-works-net` (role `op-works-network`, only `Host.Config.Network`) exists for port groups; `10.27`, `10.28` and `10.29` from `.1.0` onward are free.

The kit for these steps is `tf-config/test-tenants/`, run by [`docs/runbooks/tenant-spike.md`](../../runbooks/tenant-spike.md).

## Steps

1. **OPNsense's assignment API** (26.7.7). Record which privilege a key needs for `interfaces/assignment` and the interface settings.
2. **Uplink path.** Record how the ESXi host reaches OPNsense (uplink NIC, any switch, OPNsense's parent interface) and trunk a small VLAN ID range for tenants along it. Found (2026-12-11): vmnic0 reaches OPNsense's igb1 through a Cisco CBS250 switch (GE8 to GE10); public and private are direct cables to `igb2` and `igb3` (owner).
3. **Port group by Terraform.** As `op-works-net` (the VM account stays without the privilege), create `t_scratch1` and `t_scratch2` with `vsphere_host_port_group` from a workstation. Set promiscuous mode, MAC changes and forged transmits to reject. Confirm the legacy port groups are untouched and the VM account's check still passes.
4. **VLAN devices by Terraform.** Create the two VLAN devices with the pinned `browningluke/opnsense` (`opnsense_interfaces_vlan`) on the uplink's parent.
5. **Assign.** Assign `t_scratch1` through the API (`interfaces/assignment/add_item`, then its settings and `reconfigure`) with a generic Terraform REST resource, gateway `10.27.1.1/28`, and record the identifier (`optN`) OPNsense chose. Assign `t_scratch2` (gateway `10.27.1.17/28`) by hand in Interfaces → Assignments, time it, and check the API shows it with its address, which is the fallback the worker verifies.
6. **Kea beside ISC.** Enable Kea DHCPv4 on the two scratch interfaces only (`opnsense_kea_dhcpv4_subnet`), with ISC still serving the legacy interfaces. Record whether both run and the legacy leases keep working. If not, write the steps to move the legacy interfaces to Kea.
7. **Isolation.** Two VMs on `t_scratch1` reach each other; a VM on `t_scratch2` can't reach them until a pass rule from `t_scratch2` to one VM's port is added; all three resolve DNS and reach the package mirrors through a baseline rule.
8. **Move a VM by editing it.** Change one scratch VM's network from a legacy port group to `t_scratch1` with Terraform. Record whether vsphere changes it in place, that the new address arrives after a reboot, that the DNS record needs a second apply, and how long OPNsense's host alias takes to follow.
9. **Remove** the scratch interfaces, devices, port groups and VMs, in that order.

## Edge cases

- **MTU** across the uplink and VLAN devices.
- **Interface removal in OPNsense** needs the assignment deleted before the VLAN device; record the order for tenant deletion.
- **The 13-VM limit** of a /28: confirm Kea hands out exactly the 13 usable addresses beside the gateway.

## Findings (2026-12-11)

Recorded on #176 and carried into ADR 0021 (sections 2, 5, 7 and 8) and the ACCESS-SEGMENTS spec:

- **Assignment API:** works on 26.7.7 with a key whose user has only **Interfaces: Assignments**. One `add_item` with `if`, `descr`, `enable`, `type4: staticv4` and `ipaddr` in CIDR form assigns the interface with its address. It locks the new assignment, so removal clears `lock` first.
- **VLAN devices:** OPNsense names them `vlanNN`, and the provider doesn't read the name back.
- **Uplink:** through the switch, which needed the tenant range created and allowed on GE8 and GE10. Adding the VLANs reset nothing.
- **Kea beside ISC:** fails (both bind port 67). Every interface moves to Kea first (DHCP-KEA).
- **DHCP to a tenant VM** worked (through ISC during the spike).
- **Addresses used:** the kit moved to the reserved range during the spike: VLANs 2701 and 2702, gateways `10.27.192.1/28` and `10.27.192.17/28` (step 5's `10.27.1.x` addresses were replaced).
- **Not done:** isolation and the VM move. Both are now acceptance checks of ACCESS-SEGMENTS, with `tf-config/test-tenants/check.sh`.
