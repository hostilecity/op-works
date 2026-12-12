# ACCESS-SEGMENTS: tenants, one VLAN and /28 per project

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-6.6, AC-6.5, OQ-9. Decision: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md). Builds on ACCESS-SEGMENTS-SPIKE (findings on #176) and DHCP-KEA.

## Scope

- **Mockups first.**
  - A Tenants page (the projects list renamed), showing each tenant's posture, VLAN, /28 and VM count against 13, plus a "Legacy" badge.
  - Create tenant (for a project already in `console.yml`): posture and the plan.
  - The fallback pause with the assignment step, shown only if OPNsense's API refuses.
  - "Move to tenant VLAN" on a legacy VM's page.
  - Grant forms with tenant sources and the "already allowed inside this tenant" message.
- **`config/console.yml`:** each posture's /20 and VLAN range (public `10.28.192.0/20` and 2801–2899, protected `10.27.192.0/20` and 2701–2799, private `10.29.192.0/20` and 2901–2999; proposed, ADR 0021 section 2), and each posture's parent interface on OPNsense.
- **`Tenant`,** a new table keyed by project name (projects stay `console.yml` entries and Terraform roots): posture, VLAN ID, /28, OPNsense interface identifier, and state (`creating`, `awaiting_assignment`, `ready`). A project with no row is legacy. Allocation picks the posture's next free /28 and VLAN ID, under a lock. Creating whole new projects from the console is out of scope (a later issue).
- **The platform tenant (proposed)** is a row for protected's existing /24 and interface: no port group, VLAN device, assignment or DHCP is generated for it (its Kea subnet is set up by hand in DHCP-KEA), only its alias and rules. Platform's temporary spike VMs on public stay legacy until removed.
- **Two credentials:**
  - A new ESXi integration ("ESXi host networking") for the owner's `op-works-net` account (only `Host.Config.Network`), is opened only for runs of `tf-config/projects/host/` (port groups, its own state, proposed).
  - The VM integration's check keeps refusing everything under `Host.Config.*` (`Integrations::Checks::Vsphere::FORBIDDEN`).
  - The OPNsense key gains the assignment privilege.
- **Change kind `tenant`** (two changes and an assignment, ADR 0021 section 5 "How it runs"; the Terraform is `tf-config/modules/tenant`, `tf-config/projects/host/` and the network project's `tenants.tf`, reading `tf-config/generated/tenants.tfvars`):
  1. The port group `t_<tenant>` in the host root, with its VLAN ID and promiscuous mode, MAC changes and forged transmits set to reject; then the OPNsense VLAN device in the network project.
  2. The worker finds the VLAN device's name by parent and tag (OPNsense names it `vlanNN`; the provider leaves it empty). The interface is assigned, described `t_<tenant>`, enabled and given its gateway address by a generic REST resource in the generated Terraform: one `interfaces/assignment/add_item` with `if`, `descr`, `enable`, `type4: staticv4` and `ipaddr` as `<gateway>/28`, then `reconfigure` (proved on 26.7.7 by the spike). If the API refuses, the run pauses in `awaiting_assignment` with the exact steps, and "I've assigned it" makes the worker verify over the API.
  3. The worker reads the interface's identifier (`optN`) and writes it into the generated interface map (`networks.auto.tfvars` gains tenants) that rules use.
  4. Kea DHCPv4 for the /28, the interface added to Kea's interface list (read, add only this interface, write back: the list also holds the hand-made interfaces), the tenant alias, posture rules, the baseline, and a block rule last on the interface.

  The plan refuses any change to an OPNsense interface not described `t_<tenant>`.
- **The baseline moves here from ACCESS-DEFAULT-DENY**, since every tenant needs it from its first VM. The platform tenant's also covers image build and test-boot VMs: Debian's archive (`deb.debian.org` alone: the preseed takes security updates from its `debian-security`) and Ubuntu's, on 80 and 443 and the fleet agent's release download. Per tenant: DNS to OPNsense, each image family's time source, the package mirrors, the fleet agent's API, and SSH from the worker (Ansible) and the runner (Kamal) to every tenant's VMs, whatever their posture.
- **VM requests** for a tenant that isn't `ready` are refused with a link to it. `modules/placement` and `InstanceFile` take the tenant's port group, and the per-VM network picker shows only for legacy projects.
- **Grants** (modules/access):
  - Sources are a tenant alias, a legacy network or the internet; the target is a VM's host alias and ports.
  - The rule goes on the source's interface.
  - A posture refuses sources it doesn't accept (proposed, ADR 0021 section 2).
  - `same_tenant?` adds no rule and shows the message; `same_network?` stays for legacy networks.
  - Egress grants from a tenant's VMs are made per tenant (proposed). Existing instance-sourced grants from legacy VMs keep working until their VM moves.
- **Move to tenant VLAN** on a legacy VM: a change request on the VM's project.
  1. Change its port group in place and apply.
  2. Reboot the guest and wait for its new DHCP address.
  3. Run a second plan and apply to update its DNS record.
  4. Wait out the record's time to live before marking the move done, so OPNsense's host alias has followed.

  The request lists every place known to hold the old address: fleet-cmdb's host record, SSH known_hosts, Kamal hosts, and the GitHub variables `TRUSTED_PROXIES` and `IMAGE_BUILD_HTTP`. The console VM is refused.
- **The runner** becomes a `ci` tenant on protected (proposed).

## Edge cases

- **Pools or VLAN IDs used up:** creating a tenant is refused with the reason. A posture runs out at its 99th tenant, when its VLAN range is used up (its /20 has room for 256).
- **A full tenant** (13 VMs): requests are refused, naming the limit.
- **In the fallback, the owner never assigns the interface:** the run stays paused. Cancelling it removes the port group and VLAN device by Terraform.
- **Assignment done wrong** (another name or address): verification names what differs and stays paused.
- **Deleting a tenant** needs it empty. Its interface leaves Kea's interface list; the assignment's lock is cleared (`set_item` with `lock: 0`, since `add_item` locks it and `del_item` refuses a locked one), then it's removed by its identifier, then the VLAN device (by API, or a paused hand step if the API refuses), then the port group.
- **A posture change** is a move of every VM to a new /28 in another pool, one change request per VM, after the new tenant VLAN is ready.
- **Legacy VLANs and the platform tenant's interface** are never touched by Terraform. Retiring one is the owner's, once empty.
- **The uplink isn't trunked** for a new VLAN ID: verification succeeds in OPNsense but the first VM gets no DHCP lease, and the run's page names the trunk as the likely cause.
- **Lock-out guard:** no change may cut the platform tenant from OPNsense's API, GitHub or the state bucket.

## Test notes

- Specs: allocation (next free, VLAN range exhausted), the change kind's states and verification, posture source checks, `same_tenant?`, the move's address list, and the refusal for the console VM.
- AC-6.5 recorded on the homelab with two real tenants, including the checks the spike left undone: two VMs in one tenant reach each other; a VM in the other can't until a grant is added; DNS and the mirrors work through the baseline; ESXi isn't reachable; no IPv6 (`tf-config/test-tenants/check.sh` runs these).
- A legacy VM moved by editing it gets an address on its tenant's VLAN after a reboot, and its DNS record follows on the second apply.
