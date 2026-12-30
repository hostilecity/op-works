# VPN-NETWORK: the VPN is a source of inbound rules

Implementation details for the GitHub issue with this key. Requirements: FR-6.3, FR-6.7. Decision: [ADR 0024](../../decisions/0024-tenant-postures-explicit-egress.md) section 1, as amended on 2026-12-30. Built, and not tried on the homelab yet.

- **What it is:** `VpnNetwork`. In a tenant's access file, a rule `from = "network"`, `source = "vpn"`. It is no network of an instance's (`InstanceFile::PLACEMENT_NETWORKS`), so nothing else that lists networks has it.
- **Where it is set:** `network_interfaces.vpn` in the network project's `networks.auto.tfvars`, by the owner. The worker records it from a plan of main (`NetworkSetting`), and VPN is offered from then on. How: [console-setup.md](../../runbooks/console-setup.md#network-access-policies-access-policies), step 7.
- **What it can't be:** a group's name, or the interface of a tenant, WAN or a legacy network. The network project's plan refuses those at every plan, so also once a tenant is given the VPN's number. The console doesn't offer VPN then, and an approval names the network that the interface really is.
- **The rule:** on the VPN's interface, from that interface's own net, with reply-to off (`modules/tenant_access`). OPNsense takes the net from the addresses on the interface, so a WireGuard tunnel address with /32, or OpenVPN's topologies other than "subnet", lets no client in.
- **When it goes:** the console doesn't know the VPN's addresses, so what is connected may stay open for a while, and the approval says so.

## To try on the homelab

1. With the setting in place, a rule from VPN to an exposed port, and a device on the VPN that reaches it.
2. The same device on a port that has no rule, once no wide rule is left: refused.
