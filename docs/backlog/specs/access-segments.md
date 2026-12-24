# ACCESS-SEGMENTS: tenants, one VLAN and /28 per project

> **2026-12-13, ADR 0023:** a tenant is now its own row and root, legacy tenants are never converted, and part 3's in-place "Move to tenant" is replaced by a cross-state move (TENANT-MOVE). Create tenant takes a name, not a project (TENANT-CREATE). The rest stands.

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
- **The console's own move** ends the run that starts it (the VM reboots): it's done by hand, last, with `docs/runbooks/move-console-to-tenant.md` and `tf-config/bin/tf` (owner, 2026-12-12; ADR 0021 section 4).

## As built

Built in parts, one pull request each (#177).

**Part 1: the `tenant` change kind** (console models and worker, no screens yet).

- **`TenantRequest`** (project and posture) allocates the posture's next VLAN ID and /28 (`Tenant.allocate!`) and proposes change 1 in one transaction under the request lock. Only one tenant is created at a time: every tenant change writes the one tenants file, which a change holds while it is pending, so a second tenant is refused, with the reason, until the first is ready.
- **A tenant change** is the network project's change of `tf-config/generated/tenants.tfvars`: `files` is `[{ "tenants" => { "project", "step", "entries" } }]`, the entries being every tenant's as the file holds them. Step `create` (change 1) has two roots, the host root then the network project; step `assign` (change 2) the network project alone (`ChangeRequest#roots`).
- **Multi-root runs.** The propose and apply runs open the integrations of every root of the change, but each root's Terraform gets only its own credential, environment and `-var` destinations: the host root the ESXi host networking account, the network project OPNsense's key. Each root is planned in a directory of its own (a copy of the checkout with its own home), so neither root's tree holds the other's saved plan, which holds that root's sensitive variables in clear. Both run as the worker's one user, so the boundary is the environment and the directories plus the trust in main's reviewed code; the risk of code on main reading across them remains (NFR-1). The change's fingerprint is one HMAC over each root's fingerprint in order (`Runs::CombinedPlan`), and its summary names each root. The apply plans both roots on the merged commit, applies only if main didn't move and the combined fingerprint is the approved one, and then applies the host root before the network project, holding both roots' `TerraformLock` throughout. **Every apply now holds its roots' `TerraformLock`**, whatever its kind: a second apply of a held root fails at once as `locked`. The run is the network project's, so Solid Queue's `apply:network` limit queues it with access changes; only tenant changes apply the host root.
- **What a tenant change's plan may do.** No tenant change may delete or replace a tenant's port group or anything in `module.tenant`. Change 1 may also do nothing in the host root but tenants' port groups, and may not update any tenant's objects (forgetting is fine).
- **The assignment** is a run of its own (`tenant_assign`, one at a time across tenants, concurrency key `opnsense_assign`), started when change 1 is applied, with OPNsense's key only. It finds the VLAN device by the posture's parent and the tenant's VLAN ID, looking again after 10, 30 and 60 seconds; not found, the run fails as an error naming where to look (Interfaces, Devices, VLAN) and how to apply the network project by hand, and logs the keys OPNsense's VLAN rows had, since the field names (`if`, `tag`, `vlanif`, kept in `Integrations::Opnsense::VLAN_FIELDS`) aren't confirmed on the firewall yet. Then it assigns the interface (`assign!`), adds it to Kea's interfaces (`kea_serve!`), records `vlan_device` and `interface_identifier` on the tenant and proposes change 2 itself, as the run's starter. A retry converges: an assignment already made as asked is kept, and change 2 is proposed once (again only if the last was closed unmerged). Only a tenant `creating` or `awaiting_assignment` is assigned, never one `deleting`.
- **The fallback.** If OPNsense refuses (`Integrations::Opnsense::Refused`; `Forbidden` for HTTP 401, 403 or 404, a key without Interfaces: Assignments or a firewall older than 26.7), the tenant goes to `awaiting_assignment` with OPNsense's reason, masked, as its note, and the run fails as refused. The project's page (part 2, PROJECT-PAGES) shows the hand steps: assign the interface, add it to Kea's interfaces, and enter the `optN` OPNsense gave it. "I've assigned it" starts the run with step `verify` and that identifier. It checks it with a read the key can make, the assignments, else the interfaces overview (field names not yet confirmed); if the key can read neither, it takes the identifier as entered and the tenant's note says it wasn't checked. It never writes to OPNsense, Kea included. What differs is kept as the note, and the tenant keeps waiting. "Try again" repeats step `assign`, for when the owner has since granted the privilege. If OPNsense assigns the interface but refuses adding it to Kea, the message says it is assigned and the hand step is Kea's alone. An error that may pass (HTTP 5xx, unreachable) fails the run and leaves the tenant as it was, to try again.
- **States:** `creating` from the request until change 2 is applied (with the interface recorded once assigned), `awaiting_assignment` while the owner's hand step is awaited, then `ready`.
- **Release:** a tenant whose change 1 is rejected, or fails without being merged and can't be planned again, is removed, freeing its VLAN ID and /28. One whose change 1 merged stays, as does one whose interface was assigned.
- **Deleting** is part 5's, below.

**Part 3: VMs in tenants.**

- **Every root reads the tenants file.** A VM project declares `tenants` (name and interface only) and gives `modules/placement` its tenant's port group name (`tenant_port_group`) once the tenant's `interface` is set, so the port group exists before any VM root looks it up; `modules/placement` then outputs `tenant_network_id` (null before). `tf-config/bin/tf` passes the file to every root.
- **Requests** go into the project's tenant: `InstanceFile` network `tenant` (`module.placement.tenant_network_id`), and the per-VM network picker is gone. The form's Project select lists every project, with those that can't take a VM disabled and the reason beside them (no tenant, not ready, full); reached by its address with such a project (`?project=`), the form says why before it is filled. It never reads the top bar's chooser. A tenant's VMs are counted from main (`Tenant.placed?`) plus requests and moves not applied yet, against 13.
- **Move to tenant** is a card on the instance's Settings tab and a change of kind `move` on the VM's project, confirmed by typing the VM's name:
  - The VM's generated file is written again with network `tenant`.
  - **A hand-written file is converted first (owner, 2026-12-12):** a pull request of its own rewrites it in the generated form, and its plan shows no changes. Until then the move is refused with that reason. A plan records the network each instance file names (`Instance#network`) and, for a file byte for byte in the generated form, its values (`Instance#file_values`), so a converted file is resized, retired and moved like one the console wrote. No override files.
  - The plan must update the VM in place, its network card's `network_id` and nothing else of its module: no replace, no drift, no DNS record. Planned again after an apply stopped part way, the VM may plan no change and its DNS record an update.
  - The apply, in the same run: the in-place change, then a restart of the guest (`RebootGuest` over the vSphere API, which needs `VirtualMachine.Interact.Reset` on the VM account; owner, 2026-12-12; without it the run asks the owner to restart it by hand and waits all the same; a VM vSphere doesn't find stops the run), then up to 15 minutes for an address in the tenant's DHCP range (from guest tools), then a plan targeted at the VM's DNS record, which may change only that record, and its apply, under the project's apply lock. Anything else in that plan, no address, or vSphere unreadable stops the run with the change merged, for Plan again. Either way a plan refreshes the instances.
  - The card and the run name what may still hold the old address (fleet-cmdb's host record, SSH known_hosts, Kamal hosts, `TRUSTED_PROXIES`, `IMAGE_BUILD_HTTP`). The run doesn't wait out the record's hour (owner, 2026-12-12): it logs when OPNsense's host alias will have followed.
  - Refused: no tenant or not ready, a VM not created yet, a hand-written file, an open change on its file or its access, egress or grants from it (rules on its legacy interface, until part 4 rewrites the access file), a full tenant, and **the console's own VM** (`console_vm` in `config/console.yml`). The propose run refuses a VM whose guest tools report a static address, and warns when they don't say. While a move is open, its access, services and backups wait, and no grant is made from it.
  - **The console's own VM moves by hand (owner, 2026-12-12):** its card links to `docs/runbooks/move-console-to-tenant.md`.
- **Requests** never take the top bar's project: Request VM links carry none, a project that can't take a VM is never chosen for the operator, and Open pull request stays off until one that can is.
- **Capacity** counts each VM once: one placed on main, and one on its way (a request or move not applied), never both.
- **Access** for a VM already in its tenant is refused on its Access card until grants from tenants arrive (part 4).

**Part 4: grants from tenants.**

- **`modules/access`** takes `tenant` (a VM in its tenant: network `tenant`) and `tenants`, the network project's `local.tenant_access` (each ready tenant's interface and its /28's alias `opw_t_<project>`). A grant `from = "tenant"` is a pass rule on the source tenant's interface, from its alias, to the VM's host alias and ports. A VM in a tenant has its egress on its tenant's interface, from the tenant's alias. Legacy files are written as before: `tenant` and `tenants` appear only in a file that uses a tenant.
- **Sources** (`AccessRequest`), for a VM in its tenant, by its posture (ADR 0021 section 2): public takes tenants, legacy /24s, legacy VMs and the internet; protected all but the internet; private nothing (its card says so, apart from the baseline's management flows). A VM on a legacy /24 takes every source as before, tenants included.
  - Only ready tenants are offered. A grant from the VM's own tenant is refused with "Already allowed inside this tenant", and the form says so.
  - A VM in a tenant is never a source: the form offers only VMs still on a legacy /24, and naming one in a tenant says to grant from its tenant.
  - A grant from a VM that has since moved stays (its rule no longer matches its traffic) and is flagged on the card: grant from its tenant, then revoke it.
- **Egress is per tenant.** It stays in each VM's access file, but for a VM in a tenant the rule is the tenant's. The card lists the egress the tenant's other VMs hold, each with the VM to stop it on, and refuses a duplicate.
- **A moved VM's access file follows it.** Once a move is applied, the worker opens a change writing its access file as its tenant's (`AccessRequest.follow_move!`), so its egress becomes the tenant's rule; the Access card does the same with the VM's next change if that couldn't open. So part 3's refusal of a VM with egress is lifted, and the Move card says its egress follows it.
- **Grants from a VM on other VMs** sit in those VMs' files, which no move rewrites, so a move is still refused while any names it as a source: grant from its tenant on each, revoke them, then move it (review of #229).
- **Review of #230:**
  - **Posture is enforced three times:** by the form, by `Generated::AccessFile` (given the tenant's posture), and by `modules/access`, whose `tenants` now carry `posture` (a protected tenant's VM takes no internet grant, a private one's none). `local.tenant_access` is built from `modules/tenant`'s `interface` and `alias` outputs, so access rules depend on the tenant's objects. `modules/access/tests/plan.tftest.hcl` covers tenant grants, tenant egress and the validations.
  - **A move into a tenant** is refused while the VM holds a grant the tenant's posture refuses, naming what to revoke; `follow_move!` never copies such a grant, nor egress another VM of the tenant already holds. It logs when an open access change makes it wait.
  - **An access change's plan** may change only `module.access_*`: anything else in the network project is main's to apply first, and a tenant object's removal is refused.
  - **Tenant egress** is de-duplicated against open access changes too. Retiring a VM that holds some of its tenant's egress is a warning, on the card and in the run, not a refusal: the same egress can't be added on another VM while it holds it, so it's added again once the removal applies.
  - A grant from the VM's own tenant, made before it moved there, is flagged: "Already allowed inside this tenant: revoke this".
- **Not here:** the project's Access tab (in, out and inside the tenant) is PROJECT-PAGES (part 2).

**Part 5: deleting tenants.**

- **One action from any state**, on the tenant's card (`tenants/_delete`), confirmed by typing the project's name: **Delete** a ready tenant, **Cancel** one stuck in the fallback, **Clear** a row its creation left (change 1 failed after its merge, rejected, or failed unmerged in a way release didn't cover). A deletion under way says its next step and goes on with **Continue deleting**. Until PROJECT-PAGES (#228) gives the project a page, the card lives at `/projects/<project>/tenant`, linked from a VM's Network card; the project's page takes the partial.
- **Refused** while a VM is in the tenant or a request or move is on its way there; while an access file names it, on main or in an open change (a VM in it, or a grant from it), since `local.tenant_access` is built from `module.tenant`'s outputs; while another tenant is being created or deleted, a tenants-file change is open, another tenant's change is merged and stuck, or an assignment or unassignment run is going.
- **The steps**, each chosen by what main and OPNsense still hold (`Tenant#deletion_step`):
  1. **drop** (network project): the file without the tenant's `interface`; its rules, Kea subnet and alias go. Only while main sets the interface.
  2. **unassign** (`Runs::TenantUnassignJob`, OPNsense's key only): out of Kea's interfaces, then unlock, `del_item`, `reconfigure`; one never assigned or already gone is fine. Run also for a cancelled fallback, since the owner may have assigned it by hand. If OPNsense refuses, the card shows the hand steps and "I've unassigned t_<project>", which checks it with a read (or takes the owner's word when the key can't read assignments).
  3. **remove**: the file without the tenant, applied in the network project first (the VLAN device), then the host root (the port group), under one approval.
  4. **clear**: the row goes, freeing its VLAN ID and /28. A tenant main never held is cleared at once.
- **A stuck tenant change** from the creation (create or assign, merged and its apply failed) is **superseded** by the deletion: a change state of its own, no longer pending, so the deletion can write the file. The deletion's own drop or remove is never superseded: while one is merged and not applied, the step is **retry**, and only Plan again on it goes on (a remove whose network project applied and host root failed keeps the row). A change that stopped around its merge (`plan_again?`, not merged) refuses the deletion until Plan again learns whether GitHub merged it.
- **Two stopped deletions block each other** (known, no rule for it): each is refused with "one tenant at a time", and neither page has a way on. The console refuses to start the second, so only rows changed outside it get there. Both stay among what needs the owner.
- **The hand step is checked** with reads: no assignment described `t_<project>`, else none in the interfaces overview, and Kea's list without the recorded identifier. If the key can read none of it, the tenant keeps waiting with an "Unchecked" note, and only a second confirmation goes on.
- **Plan checks:** a drop or remove plan may only delete `module.tenant["<project>"]` and `vsphere_host_port_group.tenant["<project>"]` objects, never the VLAN device in the drop step; a forget, create or update, or anything else in either root, is refused.
- **One OPNsense interface run at a time:** the assignment and unassignment runs share solid_queue's concurrency group `opnsense`.
- **Pull requests of tenant changes closed unmerged** (rejected, failed for good, or the changes of a cleared tenant) are closed on GitHub by a worker run (`Runs::PullCloseJob`, GitHub's token only); a merged or closed one is left alone, and one that isn't the change's own (its `console/change-<id>` branch in this repository, into main) is refused.
- **Not here:** the project's page itself (PROJECT-PAGES), and creating a tenant from the console, which waits for that page too.

## Test notes

- Specs: allocation (next free, VLAN range exhausted), the change kind's states and verification, posture source checks, `same_tenant?`, the move's address list, and the refusal for the console VM.
- AC-6.5 recorded on the homelab with two real tenants, including the checks the spike left undone: two VMs in one tenant reach each other; a VM in the other can't until a grant is added; DNS and the mirrors work through the baseline; ESXi isn't reachable; no IPv6 (`tf-config/test-tenants/check.sh` runs these).
- A legacy VM moved by editing it gets an address on its tenant's VLAN after a reboot, and its DNS record follows on the second apply.
