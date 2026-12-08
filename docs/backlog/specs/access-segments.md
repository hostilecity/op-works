# ACCESS-SEGMENTS: one VLAN per project on protected and private

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-6.6, OQ-9. Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md), amended 2026-12-08.

Owner's direction (2026-12-08): access is enforced by OPNsense only, never by firewall rules inside VMs or Docker. Traffic within one subnet never reaches OPNsense, and a standalone ESXi host's standard vSwitch can't isolate ports (private VLANs need vCenter's distributed switch), so protected and private are split into one VLAN per project. The images' static nftables baseline is left as it is.

## Scope

- **`config/console.yml`** gains, per network, a VLAN ID range and an address block to carve subnets from (for example protected: VLANs 110–149, `10.10.0.0/18` in `/26`s). Public is unchanged.
- **A segment** is a project on a network: an ESXi port group on the existing vSwitch with its VLAN ID (`vsphere_host_port_group`, which works on a standalone host), an OPNsense VLAN interface with the subnet's gateway address, and DHCP or static addressing matching how VMs get addresses today. It is written to `tf-config/projects/network/segment_<project>_<network>.tf` (OPNsense) and `tf-config/projects/platform/` or a host-level project (port group), each through a change request.
- **Spike first:** whether `browningluke/opnsense` 0.26.0 can create and assign a VLAN interface and its DHCP range. Where it can't, the change request's plan lists the owner's hand steps in OPNsense, and the console checks they were done (by reading the interface over the API) before the VM change applies.
- **The VM module** puts a VM on its project's segment for its network; a new project's first VM creates the segment in the same change request.
- **Grants:** same project, same network: no rule, "already allowed by the project's segment". Across projects: a pass rule from the source's host alias (or segment net, for a network grant) to the target's alias, on the source segment's interface.
- **Migration** of today's VMs on protected and private: one change request per project, listing each VM's old and new address, its DNS name, and a pause for the owner to confirm. The console VM and lb are in the platform project, so the tunnel's path stays inside one segment.

## Edge cases

- **Uplink tagging.** The ESXi uplink to OPNsense must carry the new VLAN tags (a trunk on any physical switch between them). The first segment's plan says so, and the spike checks it.
- **Address changes.** Rules use DNS names (FR-6.4), but anything holding an IP (fleet-cmdb's host records, SSH known_hosts, Kamal's `deploy.yml` hosts, cloud-init's datasource) must be checked per VM; the migration plan lists them.
- **Running out.** A network whose VLAN range or address block is used up refuses new projects with the reason.
- **Moving a VM to another project** means a new address on another segment; the change request says so.
- **Retiring a project's last VM** leaves the segment until the owner removes it in a change request; it is never removed silently.
- **DNS and the baseline** apply to each segment, so a new segment can resolve names and reach its package mirrors before any grant exists.
- **Broadcast traffic** (mDNS, DHCP) stays inside a segment.
- **The console can't lock itself out:** the plan refuses a change that would cut the console VM's segment from OPNsense's API, GitHub or the state bucket.

## Test notes

- Specs for VLAN and subnet allocation (next free, exhausted, config change), the same-project grant message, and the generated files.
- A recorded homelab run: a scratch project's segment, two VMs in it reaching each other, a VM in another project refused until a grant is applied.
