# ACCESS-SEGMENTS: one VLAN per project on protected and private

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-6.6, AC-6.5, OQ-9. Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md), amended 2026-12-08. Builds on ACCESS-SEGMENTS-SPIKE (OQ-15).

Owner's direction (2026-12-08): access is enforced by OPNsense only, never by firewall rules inside VMs or Docker. Traffic within one subnet never reaches OPNsense, and a standalone ESXi host's standard vSwitch can't isolate ports (private VLANs need vCenter's distributed switch), so protected and private are split into one VLAN per project. The images' static nftables baseline is left as it is.

## Scope

- **Mockups first:** `access.html` (the "same network as fleet, no rule needed" row and the same-network warning become per-project), `request.html`'s Network hint (the project picks the segment), and a segment line on the instance page.
- **`config/console.yml`** gains, per network, a VLAN ID range and an address block to carve subnets from (for example protected: VLANs 110–149, `/26`s of a block the owner sets). Public is unchanged.
- **Adopt, don't move.** Today's "Protected Network" port group and subnet become the platform project's segment. Only `console` and `lb` are on protected and nothing is on private, so no VM changes address. The console never moves its own VM; a move, if ever needed, is done by hand with `bin/tf`.
- **A segment** is a project on a network: a port group on the existing vSwitch with its VLAN ID, an OPNsense VLAN interface with the subnet's gateway, and addressing by the DHCP backend the spike names.
  - **Port groups are an owner hand step.** Creating one needs `Host.Config.Network`, which the ESXi integration must not hold (P1-INTEGRATIONS, NFR-1). The change request lists the steps, and the worker verifies them by reading the vSwitch's port groups before anything else applies.
  - **OPNsense parts** are Terraform in the network project where the provider can (the spike decides), and otherwise listed hand steps verified over the API.
- **Segment creation is its own change kind** (`segment`), in the network project, applied in order: port group verified, then OPNsense's interface and addressing applied or verified, then the segment is marked ready. A VM request for a project with no segment on that network is refused until the segment is ready, with a link to create it. `modules/placement` and `InstanceFile` resolve the port group by the segment's name (`<network>-<project>`), not the network's.
- **modules/access** takes a per-segment interface map (`segment_interfaces`) instead of one interface per network. An instance grant's rule goes on the source's segment interface. A network grant uses a generated alias (or OPNsense interface group) of all that network's segments and a rule on each segment's interface, regenerated when a segment is added.
- **Grant wording:** `same_network?` stays for public (one shared subnet: can't be enforced, asks for a yes). A new `same_segment?` covers protected and private: no rule, "already allowed by the project's segment". Across projects, an OPNsense rule as usual.
- **The runner.** `runner-vms.md` puts `runner` (which runs Deploy workflow code) in platform on protected, which would share a segment with the console and lb, so its "block RFC 1918" rule would not separate them. Proposed: the runner gets its own project (`ci`) on protected, hence its own segment; it is stateless, so it is requested fresh rather than moved.

## Edge cases

- **Topology** (from the spike): a tagged uplink to a separate OPNsense box, or, if OPNsense is a VM here, a VLAN 4095 trunk port group with VLAN devices on one vNIC (one vNIC per segment runs out at ten).
- **Addresses held outside DNS** for new segments: fleet-cmdb's host records, SSH known_hosts, Kamal's `deploy.yml` hosts, and the GitHub variables `TRUSTED_PROXIES` (lb's LAN address) and `IMAGE_BUILD_HTTP` (the console's address). They don't change for platform, which is adopted in place.
- **Running out.** A network whose VLAN range or address block is used up refuses new segments with the reason.
- **Moving a VM to another project** means a new address on another segment; the change request says so.
- **A project's last VM retired** leaves the segment until the owner removes it in a change request; never removed silently.
- **DNS and the baseline** apply to each segment, so a new segment resolves names and reaches its package mirrors before any grant exists.
- **Broadcast traffic** (mDNS, DHCP) stays inside a segment.
- **Lock-out guard:** the plan refuses a change that would cut the console's segment from OPNsense's API, GitHub or the state bucket.

## Test notes

- Specs for VLAN and subnet allocation (next free, exhausted, config change), the change kind's order and verification, `same_segment?` versus `same_network?`, the network alias regeneration, and the generated files.
- AC-6.5 recorded on the homelab: a scratch project's segment, two VMs in it reaching each other, a VM in another project refused until a grant is applied.
