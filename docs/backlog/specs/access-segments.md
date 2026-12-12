# ACCESS-SEGMENTS: tenants, one VLAN and /28 per project

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-6.6, AC-6.5, OQ-9. Decision: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md). Builds on ACCESS-SEGMENTS-SPIKE (findings on #176) and DHCP-KEA.

## Scope

- **Mockups first** (`docs/mockups/console/`: `tenants.html`, `tenant-new.html`, `tenant-change.html`, and the Network section of `instance-v2-settings.html` and the grant form of `instance-v2-access.html`).
  - A Tenants page (the projects list renamed), showing each tenant's posture, VLAN, /28 and VM count against 13, plus a "Legacy" badge.
  - Create tenant (for a project already in `console.yml`): posture and the plan.
  - The fallback pause with the assignment step, shown only if OPNsense's API refuses.
  - "Move to tenant VLAN" on a legacy VM's page.
  - Grant forms with tenant sources and the "already allowed inside this tenant" message.
- **`config/console.yml`:** each posture's /20 and VLAN range (public `10.28.192.0/20` and 2801–2899, protected `10.27.192.0/20` and 2701–2799, private `10.29.192.0/20` and 2901–2999; proposed, ADR 0021 section 2), and each posture's parent interface on OPNsense.
- **`Tenant`,** a new table keyed by project name (projects stay `console.yml` entries and Terraform roots): posture, VLAN ID, /28, OPNsense interface identifier, and state (`creating`, `awaiting_assignment`, `ready`). A project with no row is legacy. Allocation picks the posture's next free /28 and VLAN ID, under a lock. Creating whole new projects from the console is out of scope (a later issue).
- **No platform tenant (owner, 2026-12-12):** protected's /24 is legacy like public's and private's. Its VMs, console and lb included, move into their projects' tenants by hand from Settings; image builds stay there until an `images` tenant exists (ADR 0021 section 4). A VM request needs its project's tenant to be ready: the per-VM network picker goes away, and no new VM is made on a legacy /24.
- **Two credentials:**
  - A new ESXi integration ("ESXi host networking") for the owner's `op-works-net` account (only `Host.Config.Network`), is opened only for runs of `tf-config/projects/host/` (port groups, its own state, proposed).
  - The VM integration's check keeps refusing everything under `Host.Config.*` (`Integrations::Checks::Vsphere::FORBIDDEN`).
  - The OPNsense key gains the assignment privilege.
- **Change kind `tenant`** (two changes and an assignment, ADR 0021 section 5 "How it runs"; the Terraform is `tf-config/modules/tenant`, `tf-config/projects/host/` and the network project's `tenants.tf`, reading `tf-config/generated/tenants.tfvars`):
  1. The port group `t_<tenant>` in the host root, with its VLAN ID and promiscuous mode, MAC changes and forged transmits set to reject; then the OPNsense VLAN device in the network project.
  2. The worker finds the VLAN device's name by parent and tag (OPNsense names it `vlanNN`; the provider leaves it empty), then assigns the interface itself through OPNsense's API, as the merged tenants file declares it: one `interfaces/assignment/add_item` with `if`, `descr` (`t_<tenant>`), `enable`, `type4: staticv4` and `ipaddr` as `<gateway>/28`, then `reconfigure` (proved on 26.7.7 by the spike). It adds the interface to Kea's interface list (read, add only this one, write back).
  3. The worker records the identifier (`optN`) on the tenant and proposes change 2: the tenants file with `interface` set.
  4. Change 2's plan: Kea DHCPv4 for the /28, the tenant alias, the baseline, posture rules, and a block rule last on the interface.

  The plan refuses any change to an OPNsense interface not described `t_<tenant>`.
- **The baseline moves here from ACCESS-DEFAULT-DENY**, since every tenant needs it from its first VM. The legacy protected /24's rules also cover image build and test-boot VMs, until they move: Debian's archive (`deb.debian.org` alone: the preseed takes security updates from its `debian-security`) and Ubuntu's, on 80 and 443 and the fleet agent's release download. Per tenant: DNS to OPNsense, each image family's time source, the package mirrors, the fleet agent's API, and SSH from the worker (Ansible) and the runner (Kamal) to every tenant's VMs, whatever their posture, from the networks in `tenant_management` (the legacy protected /24 until they move).
- **VM requests** for a tenant that isn't `ready` are refused with a link to it. `modules/placement` and `InstanceFile` take the tenant's port group; the per-VM network picker goes away.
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
- **Legacy /24s and their interfaces** are never touched by Terraform. Retiring one is the owner's, once empty.
- **The uplink isn't trunked** for a new VLAN ID: verification succeeds in OPNsense but the first VM gets no DHCP lease, and the run's page names the trunk as the likely cause.
- **Lock-out guard:** no change may cut the console's network from OPNsense's API, GitHub or the state bucket.
- **The console's own move** ends the run that starts it (the VM reboots): it's done last, from a runbook with `tf-config/bin/tf`, unless the move is made resumable (ADR 0021 section 4).

## As built

Built in parts, one pull request each (#177).

**Part 1: the `tenant` change kind** (console models and worker, no screens yet).

- **`TenantRequest`** (project and posture) allocates the posture's next VLAN ID and /28 (`Tenant.allocate!`) and proposes change 1 in one transaction under the request lock. Only one tenant is created at a time: every tenant change writes the one tenants file, which a change holds while it is pending, so a second tenant is refused, with the reason, until the first is ready.
- **A tenant change** is the network project's change of `tf-config/generated/tenants.tfvars`: `files` is `[{ "tenants" => { "project", "step", "entries" } }]`, the entries being every tenant's as the file holds them. Step `create` (change 1) has two roots, the host root then the network project; step `assign` (change 2) the network project alone (`ChangeRequest#roots`).
- **Multi-root runs.** The propose and apply runs open the integrations of every root of the change, but each root's Terraform gets only its own credential, environment and `-var` destinations: the host root the ESXi host networking account, the network project OPNsense's key. Each root is planned in its own folder; the change's fingerprint is one HMAC over each root's fingerprint in order (`Runs::CombinedPlan`), and its summary names each root. The apply plans both roots on the merged commit, applies only if main didn't move and the combined fingerprint is the approved one, and then applies the host root before the network project, holding both roots' `TerraformLock` throughout. The run is the network project's, so Solid Queue's `apply:network` limit queues it with access changes; only tenant changes apply the host root. A tenant change's plan that would delete or replace a tenant's port group or anything in `module.tenant` is refused.
- **The assignment** is a run of its own (`tenant_assign`, one at a time across tenants, concurrency key `opnsense_assign`), started when change 1 is applied, with OPNsense's key only. It finds the VLAN device by the posture's parent and the tenant's VLAN ID, assigns it (`assign!`), adds it to Kea's interfaces (`kea_serve!`), records `vlan_device` and `interface_identifier` on the tenant and proposes change 2 itself, as the run's starter. A retry converges: an assignment already made as asked is kept, and change 2 is proposed once (again only if the last was closed unmerged).
- **The fallback.** If OPNsense refuses (`Integrations::Opnsense::Refused`, such as HTTP 403 for a key without Interfaces: Assignments), the tenant goes to `awaiting_assignment` with OPNsense's reason as its note, and the run fails as refused. The tenant's page (part 2) shows the hand steps; "I've assigned it" starts the run with step `verify`, which checks the assignment over the API (`verify`), keeps what differs as the note if it isn't as asked, and otherwise carries on as above. An error that may pass (HTTP 5xx, unreachable) or a missing VLAN device fails the run and leaves the tenant as it was, to try again.
- **States:** `creating` from the request until change 2 is applied (with the interface recorded once assigned), `awaiting_assignment` while the owner's hand step is awaited, then `ready`.
- **Release:** a tenant whose change 1 is rejected, or fails without being merged and can't be planned again, is removed, freeing its VLAN ID and /28. One whose change 1 merged stays, as does one whose interface was assigned.
- **Not yet:** cancelling a tenant stuck in the fallback (removing its port group and VLAN device) comes with deleting tenants (part 5).

## Test notes

- Specs: allocation (next free, VLAN range exhausted), the change kind's states and verification, posture source checks, `same_tenant?`, the move's address list, and the refusal for the console VM.
- AC-6.5 recorded on the homelab with two real tenants, including the checks the spike left undone: two VMs in one tenant reach each other; a VM in the other can't until a grant is added; DNS and the mirrors work through the baseline; ESXi isn't reachable; no IPv6 (`tf-config/test-tenants/check.sh` runs these).
- A legacy VM moved by editing it gets an address on its tenant's VLAN after a reboot, and its DNS record follows on the second apply.
