# ACCESS-SEGMENTS-SPIKE: prove a tenant VLAN by hand (OQ-15)

Implementation details for the GitHub issue with this key. Requirements: FR-6.7. Decision: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md). Answers what is left of OQ-15. Like VOLUMES-SPIKE and UBI-SPIKE, a hand experiment whose findings go into ADR 0021 and the ACCESS-SEGMENTS spec.

Known (owner, 2026-12-08): OPNsense is a separate box; its interfaces use ISC DHCP; the console's ESXi role may hold `Host.Config.Network`; `10.27`, `10.28` and `10.29` from `.1.0` onward are free.

## Steps

1. **Uplink path.** Record how the ESXi host reaches OPNsense (uplink NIC, any switch, OPNsense's parent interface) and trunk a small VLAN ID range for tenants along it.
2. **Port group by Terraform.** Grant `Host.Config.Network` to the console's ESXi role and create `t_scratch1` and `t_scratch2` with `vsphere_host_port_group` from a workstation. Confirm the legacy port groups are untouched and that the integration check passes with only that extra privilege.
3. **VLAN devices by Terraform.** Create the two VLAN devices with the pinned `browningluke/opnsense` (`opnsense_interfaces_vlan`) on the uplink's parent.
4. **Assign by hand.** In Interfaces → Assignments, add both as `t_scratch1` and `t_scratch2`, gateways `10.27.1.1/28` and `10.27.1.17/28`. Time it, and check that the API (`Interfaces/Overview`) shows each interface with its address, which is what the worker will verify.
5. **Kea beside ISC.** Enable Kea DHCPv4 on the two scratch interfaces only (`opnsense_kea_dhcpv4_subnet`), with ISC still serving the legacy interfaces. Record whether both run and the legacy leases keep working. If not, write the steps to move the legacy interfaces to Kea.
6. **Isolation.** Two VMs on `t_scratch1` reach each other; a VM on `t_scratch2` can't reach them until a pass rule from `t_scratch2` to one VM's port is added; all three resolve DNS and reach the package mirrors through a baseline rule.
7. **Move a VM by editing it.** Change one scratch VM's network from a legacy port group to `t_scratch1` with Terraform, and record whether vsphere changes it in place and how the new address arrives (reboot or lease renewal).
8. **Remove** the scratch interfaces, devices, port groups and VMs, in that order.

## Edge cases

- **MTU** across the uplink and VLAN devices.
- **Interface removal in OPNsense** needs the assignment deleted before the VLAN device; record the order for tenant deletion.
- **The 13-VM limit** of a /28: confirm Kea hands out exactly the 13 usable addresses beside the gateway.
