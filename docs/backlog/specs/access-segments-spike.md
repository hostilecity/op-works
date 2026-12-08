# ACCESS-SEGMENTS-SPIKE: prove a project segment by hand (OQ-15)

Implementation details for the GitHub issue with this key. Requirements: FR-6.7. Answers OQ-15. Like VOLUMES-SPIKE and UBI-SPIKE, a hand experiment whose findings go into ADR 0016 and the ACCESS-SEGMENTS spec.

## Steps

1. Record the topology: is OPNsense a VM on this ESXi host or a separate box, and how does it connect (vNICs, port groups, a trunk, a physical switch)?
2. By hand, create a scratch segment: a port group with a VLAN ID on the existing vSwitch, the matching VLAN interface on OPNsense, its gateway address and DHCP.
3. Put two scratch VMs on it and one on another scratch segment. Check the two reach each other, the third can't until a pass rule is added, and all three resolve DNS and reach the package mirrors.
4. Try the same with `browningluke/opnsense` 0.26.0 and OPNsense's API: can they create a VLAN interface, assign it, and set its DHCP range? Record which DHCP backend this OPNsense uses (Dnsmasq, Kea or ISC) and whether its API covers it.
5. Record the privileges the OPNsense key needs beyond filter rules, aliases and NAT, and confirm the ESXi integration's account can read (not change) the vSwitch's port groups.
6. Remove the scratch segments and VMs.

## Edge cases

- **One vNIC per segment** on an OPNsense VM runs out at ten; prefer a VLAN 4095 trunk if OPNsense is a VM.
- **MTU** across the trunk and VLAN devices.
- **OPNsense's API can't assign interfaces:** record the hand steps instead; ACCESS-SEGMENTS lists and verifies them.
