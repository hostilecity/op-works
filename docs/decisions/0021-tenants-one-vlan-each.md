# ADR 0021: Tenants: each project is one VLAN with one /28, filtered only by OPNsense

- Status: Proposed; **sections 1 and 3 amended by [ADR 0026](0026-tenant-rails.md)** (owner, 2026-12-28: one to three rails per tenant); **section 2's grant sources by posture, and section 5's HTTP and HTTPS out for every tenant, amended by [ADR 0024](0024-tenant-postures-explicit-egress.md)** (owner, 2026-12-15: web egress for public tenants only; private takes protected tenants; accepted, pull request #279; his VPN as a source too, 2026-12-30, was withdrawn on 2026-12-31); **section 3's targets and egress amended by ACCESS-PORTS** (owner's decisions of 2026-12-16, approved by the owner and merged in pull requests #299 and #302): a rule's targets are explicit VM ports, and a tenant's rules and egress are in its own file, `access_tenant_<name>.tf`; **partly superseded by [ADR 0023](0023-tenants-own-roots-cross-state-moves.md)** (owner, 2026-12-13): section 1's naming, "What creating a tenant means" and "Network choice", and section 4's in-place move ("Moving a VM is an edit") and its moving into "its project's tenant". Section 5 is amended (change 1 also writes the new tenant's VM root). ADR 0023's "What this supersedes" lists each part. The owner's direction (2026-12-08) covers: OPNsense as the only enforcement, a VLAN per project called a tenant, the existing interfaces as legacy, migrating a VM by editing it, rules applying to the tenant, the address pools, and granting the host-network privilege on a separate account (`op-works-net`). Everything marked "(proposed)" awaits the owner's confirmation. The spike's findings (2026-12-11, ACCESS-SEGMENTS-SPIKE) amend sections 2, 4, 5, 7 and 8; the owner approved section 5's "How it runs" (2026-12-12), with a tenant's first change planning and applying both roots in one approval, and made the protected /24 legacy (section 4, 2026-12-12); for moving VMs (section 4, 2026-12-12) the owner decided that the console's own VM moves by hand with a runbook, that hand-written instance files are converted to the generated form before any move (no override files), that the VM account gets `VirtualMachine.Interact.Reset`, and that a move doesn't wait out the DNS record's time to live; the owner chose Kea for every interface (2026-12-11), and the reserved ranges are proposed.
- Decision issue: DEC-21 (ACCESS-SEGMENTS-SPIKE)
- Requirements: `FR-6.7`, `FR-6.3`, `FR-6.4`, `FR-6.5`, `FR-6.6`, `NFR-1`, `AC-6.5`
- Amends: [ADR 0016](0016-access-policies-in-opnsense.md) (addresses, grant and egress sources, same-network grants), and NFR-1 for one ESXi privilege
- Supersedes: the "one segment per project on each network" amendment of ADR 0016 made earlier on 2026-12-08

## Context

The owner wants every flow between VMs filtered by OPNsense and nothing else: no firewall rules inside VMs or Docker generated from grants, which the owner calls an antipattern. The images' static nftables baseline stays as it is. Traffic between two VMs on one subnet never reaches OPNsense, and a standalone ESXi host's standard vSwitch can't isolate ports (private VLANs need vCenter's distributed switch). Isolation therefore comes from giving groups of VMs their own VLANs.

Today the homelab has three /24 interfaces on OPNsense: public `10.28.0.0/24`, protected `10.27.0.0/24` and private `10.29.0.0/24`. OPNsense is a separate box, reached over the ESXi host's uplink, and its interfaces use ISC DHCP (a plugin since 26.1). The owner confirmed (2026-12-08) that `10.27`, `10.28` and `10.29` are free from `.1.0` onward, but protected's parent interface also carries the owner's home VLANs: cameras (VLAN 70, `10.27.70.0/24`) and Wi-Fi (VLAN 140, `10.27.140.0/24`), so tenants take reserved ranges clear of them (section 2). The firewall runs OPNsense 26.7.7 (owner, 2026-12-08).

OPNsense 26.7 (July 2026) moved interface assignments to its MVC API (`interfaces/assignment`, with add, set, delete and reconfigure), and 26.7.6 (October 2026) added interface configuration settings to the same page. `browningluke/opnsense` 0.26.0 has VLAN devices and Kea DHCPv4 subnets, but no assignment resource yet.

Projects today are not database records. Each is a `projects:` entry in `config/console.yml`, read at boot, and a Terraform root with its own state, providers and DNS zone. A VM's network (public, protected, private) is chosen per VM.

The owner proposed (2026-12-08): creating a project creates a VLAN; existing projects stay in a legacy VLAN until migrated by editing the VM; access rules apply to the VLAN, not the VM; and the VLAN-plus-project is called a tenant.

## Decision

### 1. A tenant is a project with one VLAN, one /28 and one posture

A tenant has:

- **One VLAN:** an ESXi port group with its VLAN ID, and an OPNsense VLAN interface.
- **One /28:** 16 addresses. OPNsense's gateway takes the first usable one, so 13 are left for VMs.
- **One posture:** public, protected or private.

VMs in one tenant reach each other freely; the tenant is the trust boundary. Everything between tenants crosses OPNsense.

The proposed parts:

- **Naming (proposed).** The console says "tenant". Terraform paths and code keep `projects/` and `project`, since renaming state folders only adds risk.
- **What creating a tenant means (proposed).** At first, it adds a VLAN to a project already listed in `console.yml`, recorded in a `Tenant` row keyed by project name. Creating whole new projects from the console (a root, a state prefix, a zone and a `console.yml` entry, which needs a restart) is a separate later issue.
- **Network choice.** A VM is made only in its project's ready tenant, and takes its posture; the per-VM network picker goes away (owner, 2026-12-12).

### 2. Postures are address pools

| Posture | Pool | Today's /24 | Tenant VLAN IDs |
|---|---|---|---|
| Public | `10.28.192.0/20` | `10.28.0.0/24` (legacy) | 2801–2899 |
| Protected | `10.27.192.0/20` | `10.27.0.0/24` (legacy, section 4) | 2701–2799 |
| Private | `10.29.192.0/20` | `10.29.0.0/24` (legacy) | 2901–2999 |

(Amended 2026-12-11, proposed.) A posture's tenants take /28s from its /20 and VLAN IDs from its range. The /20 holds 256 /28s and the range 99 IDs, so a posture holds 99 tenants, and the VLAN range is the limit. The VLAN IDs stay clear of the home VLANs (70 and 140). The /20s stay clear of the legacy /24s and the home /24s (`10.27.70.0/24`, `10.27.140.0/24`), so a posture's alias never takes in a network that isn't a tenant. The pools and ranges are set in `config/console.yml`. The console allocates the next free /28 and VLAN ID. Each pool is also an OPNsense alias, so a posture's default rule is written once.

The earlier pools (each posture's whole /16, tenants from `.1.0/24`) are superseded: a /16 alias on protected would have taken in the cameras and Wi-Fi.

**Grant sources by posture (proposed; amended by [ADR 0024](0024-tenant-postures-explicit-egress.md), 2026-12-15: private takes protected tenants, and only public has HTTP and HTTPS out built in):**

- **Public:** other tenants, the legacy networks and the internet (port forwards).
- **Protected:** other tenants and the legacy networks, never the internet.
- **Private:** nothing inbound from other tenants.

The baseline's management flows reach every tenant whatever its posture: SSH from the worker (Ansible for services, sizes and backups) and from the runner (Kamal).

### 3. Grants come from tenants and go to a VM's exposure

- **Target:** a specific VM's exposure (`shadetree-db 5432/tcp`), by its host alias as today (FR-6.4). The target sits on another VLAN, so OPNsense can enforce the port. Amended by ACCESS-PORTS (owner's decisions of 2026-12-16, approved by the owner and merged in pull requests #299 and #302): a target is one VM's exposed port, picked explicitly in a tenant's rule (a rule is a source and one or more such targets, one rule per source); no target is a port name or every VM of a tenant, and exposing a port never adds it to a rule.
- **Source:** a tenant (its /28), a legacy network (its /24) or the internet.
- **Rule placement:** the rule sits on the source tenant's interface.
- **Within one tenant:** a grant adds no rule, and the form says the tenant already allows it.
- **Within one legacy network:** a grant still can't be enforced, and still asks for a yes.
- **No single VM as a source, inside a tenant (proposed).** Inside a VLAN any VM can take another's address, so OPNsense can't tell them apart. For the same reason, an egress grant (FR-6.5) from a VM in a tenant becomes a grant from the tenant. Instance sources stay for VMs still on legacy networks. As built (ACCESS-SEGMENTS part 4): a tenant's grants and its egress use its /28's alias (`opw_t_<project>`) on its interface; egress stays in each VM's access file but is the tenant's rule, and a moved VM's access file is rewritten as its tenant's in a change of its own after the move (amended by ACCESS-PORTS, approved by the owner on 2026-12-16: a tenant's rules and its egress are in its own file, `access_tenant_<name>.tf`, and no longer in a VM's; the source being a tenant is unchanged); the posture limits of section 2 are enforced by the console's form, by the generated access file and by `modules/access`, which reads each tenant's posture from the network project.

### 4. Legacy VLANs, and migrating by editing the VM

- **Legacy stays until emptied.** The public, protected and private interfaces and their port groups stay as legacy networks, and the VMs on them keep working until they move.
- **Every existing /24 is legacy, protected's included (owner, 2026-12-12; replaces "Platform keeps protected's /24").** There is no platform tenant. Public's, protected's and private's /24s keep their interfaces and their VMs, but no new VM is made on one. Every VM on them, console and lb included, moves into its project's tenant by hand from its Settings tab. A legacy /24 is retired by hand in OPNsense once empty.
  - **SSH into tenants** comes from `tenant_management` in the network project's `networks.auto.tfvars`: the network the worker and runner are on, and its interface. That's the legacy protected /24 until they move; then the owner points it at their tenants.
  - **The console's own move is done by hand, last, with a runbook (owner, 2026-12-12).** The in-place change would cut the worker's VM off from ESXi, OPNsense, GitHub and the state bucket in the middle of its own apply, before Terraform can save state, and the restart would end the run. So its Settings tab refuses the move and links to `docs/runbooks/move-console-to-tenant.md`: the instance file changed in a pull request, then `tf-config/bin/tf` plan and apply from a machine other than the console, the restart, the address and DNS checked, the worker's reach to ESXi, OPNsense, GitHub and the state bucket checked again, and a rollback. No resumable move is built. From the platform tenant the worker still needs, behind the tenant's block on private ranges and its HTTP-and-HTTPS-only internet rule: ESXi's and OPNsense's APIs, fleet-cmdb's operator API on its private name, SMTP for alert mail, and Packer's SSH into build VMs on the legacy protected /24 (unless an `images` tenant exists first). The runbook adds them as egress on another platform VM (lb) before the move, and that egress is a rule for the whole platform tenant, lb included, since OPNsense can't tell one VM of a VLAN from another.
  - **Image builds and test boots** stay on the legacy protected /24 until an `images` tenant exists for them (proposed): they're Packer's VMs, not requested ones. They reach the preseed server on the console without crossing OPNsense only while the console is there too, so the console moves after the `images` tenant exists, or its move adds a grant from the builds' network to the preseed port.
- **Moving a VM is an edit** of its generated file. A hand-written file is converted to the generated form first, in a pull request of its own whose plan shows no changes (owner, 2026-12-12): the console never edits hand-written Terraform (ADR 0004), and no override files are used. Until then its move is refused, with that reason. "Move to its tenant's VLAN" is a change request on the VM's page, confirmed by typing the VM's name, run in this order:
  1. Apply the in-place network change.
  2. Reboot the guest.
  3. Wait for its new address from the tenant's DHCP.
  4. Run a second plan and apply to update the DNS record. `modules/vm` writes the record from the VM's address at apply time, so the first apply still holds the old one.

  OPNsense's host alias follows the DNS name, so the old address can linger for up to an hour (the record's time to live). The run doesn't wait it out (owner, 2026-12-12): it logs when the alias will have followed. The change request lists everything that may hold the old address.

  As built (ACCESS-SEGMENTS part 3, with its review): the first plan may only update the VM's network card (`network_id`), nothing else of its module; the restart needs `VirtualMachine.Interact.Reset` on the VM account (owner, 2026-12-12); the second plan is targeted at the VM's DNS record and holds the project's apply lock. A VM whose guest tools report a static address is refused. Its egress and the grants from it are rules OPNsense matches on its legacy interface. Its egress follows it: part 4 rewrites its access file as its tenant's after the move. Grants from it on other VMs are those VMs' files, which no move rewrites, so a VM that is still the source of one is refused: grant from its tenant on each and revoke them first.
- **A legacy VLAN is retired** by the owner once it is empty. Private's is empty today.

### 5. Creating a tenant: two change requests and an assignment

The firewall runs 26.7.7, so creating a tenant needs no hand step:

1. **Port group.** The ESXi port group with the tenant's VLAN ID. Promiscuous mode, MAC changes and forged transmits are all set to reject.
2. **VLAN device.** The OPNsense VLAN device on the uplink's parent interface. OPNsense names it (`vlan01`, `vlan02`, …), and the provider leaves the name empty in state (spike, 2026-12-11), so the worker finds it by parent and tag before step 3.
3. **Interface.** Assign it with its description `t_<tenant>`, enable it, and set the gateway address on the /28, through OPNsense's assignment API. The provider has no resource for this, so the generated Terraform calls the API with a generic REST resource, keeping it in the pull request like everything else. The spike proved it on 26.7.7 (2026-12-11): one `add_item` with `if` (the device), `descr`, `enable`, `type4: staticv4` and `ipaddr` as address and prefix (`10.27.192.1/28`) assigns the interface with its address, then `reconfigure` applies it. The names config.xml uses (`device`, `ipaddr` plus `subnet`) are refused. `add_item` sets `lock` on the new assignment ("prevent interface removal"), which suits a tenant: it can't be removed by accident.
4. **Record the identifier.** The worker reads the interface back and records its identifier (`optN`, chosen by OPNsense), which rules need, in a generated interface map in the network project.
5. **The rest.** Kea DHCP for the /28, the tenant's alias, its posture rules and the baseline, then the first VM.

**Deleting a tenant's interface** clears the lock first (`set_item` with `lock: 0`), then `del_item` and `reconfigure`, then the VLAN device. `del_item` refuses a locked assignment ("Interface locked, unset lock first before removal"), and it takes the identifier (`optN`), not the device name.

**How it runs (amended 2026-12-12, proposed).** The steps above can't be one plan. The interface's identifier (`optN`), which Kea's subnet, the rules and the alias need, doesn't exist until the interface is assigned, and assigning needs two API calls that a generic REST resource can't make: `add_item` then `reconfigure` to create, and `set_item` (unlock) before `del_item` to remove. So:

- **The generated tenants file.** `tf-config/generated/tenants.tfvars` is a generated file the console writes (ADR 0004). It holds each tenant's name, posture, VLAN, /28, gateway, pool, parent interface and vSwitch, and once assigned, its `interface`. The host root and the network project make tenants from it; each VM project reads it too, for its own tenant's port group name once `interface` is set (ACCESS-SEGMENTS part 3), which keeps the lookup after the port group exists.
- **Change 1, `tenant` (host and network).** It adds the tenant to the file without `interface`. Approved and merged, the worker applies the host root (the port group), then the network project (the VLAN device alone, since `modules/tenant` makes nothing else without an interface).
- **The assignment, by the worker.** After those applies, the worker finds the VLAN device by parent and tag, and assigns it through the API (`add_item`, `reconfigure`) with what the merged file declares: description `t_<tenant>`, the gateway address on the /28. It adds the interface to Kea's interface list (a read, edit and write of that one setting), and records the identifier on the tenant. It's an action the merged commit asks for, like an apply, never one of its own.
- **Change 2, `tenant` (network).** The worker proposes it at once: the same file with `interface = "optN"`. Its plan shows Kea's subnet and the alias, then the rules on the tenant's interface in order: DNS, time and the baseline (4100s), the console's grants (5000), a block on every private range and HTTP and HTTPS out (8900s; both for public tenants only, ADR 0024), and a block on the rest (9000); and on each `tenant_management` network's interface, SSH into the tenant. Approved and applied, the tenant is ready.

The owner approves twice per tenant, and each approval sees a full plan. As built (ACCESS-SEGMENTS part 1): change 1's approval binds one fingerprint over both roots' plans. Each root is planned and applied with its own credential only, in its environment and in a directory of its own, so neither root's tree holds the other's saved plan (which holds that root's sensitive variables in clear); both still run as the worker's one user, so the boundary is that environment and those directories plus the trust in main's reviewed code, and the risk of code on main reading across them remains (NFR-1). Every apply, of any change kind, holds its roots' `TerraformLock`, and change 1's holds both roots' from before the first apply to after the last. Change 1's plan may add only port groups in the host root and may not update or remove any tenant's objects. The assignment is a worker run of its own, one at a time; and one tenant is created at a time, since each tenant change holds the one tenants file. Deleting runs the other way: the tenant must have no VMs, and its grants elsewhere (`access_*.tf` naming its alias) go first; then a change removing the tenant's rules (`interface` dropped), then the worker unassigns it (unlock, `del_item`, `reconfigure`), then a change removing the VLAN device and port group.

As built (ACCESS-SEGMENTS part 5): deleting is one action from any state, confirmed by typing the project's name: Delete for a ready tenant, Cancel for one stuck in the fallback, Clear for a row its creation left behind. It's refused while a VM is in the tenant or on its way there, while an access file (on main or in an open change) names it, while another tenant is being created or deleted, while a tenants-file change is open, and while an assignment run is going. Each step is taken by what main and OPNsense still hold: a change dropping its `interface` (network project) while main sets one; then the worker's unassignment run (taking it out of Kea's interfaces, then unlock, `del_item`, `reconfigure`), also for a cancelled fallback, where the owner may have assigned it by hand; then a change removing it from the file, applied in the network project first (its VLAN device) and then the host root (its port group), under one approval; then the row goes. A tenant main never held is cleared at once. A creation's change merged but stuck is superseded by the deletion (a change state of its own), so it stops holding the file; the deletion's own changes never are: while one is merged and not applied, only Plan again goes on. A deletion's plan may only delete that tenant's own objects, never its VLAN device in the drop step; a forget, a create or anything else is refused. If OPNsense refuses the unassignment, the owner does it by hand and confirms it, and the worker checks it with reads (the assignment or the interfaces overview, and Kea's list); if the key can read none of it, only a second confirmation goes on. Tenant changes closed unmerged have their pull requests closed by a worker run (`pull_close`).

This replaces "a generic REST resource" in step 3 and "a generated interface map" in step 4.

**Fallback, if the API refuses** (an older firewall or a missing privilege), step 3 is a pause. The project's page shows the owner the exact assignment to make (the device, description `t_<tenant>`, the gateway address on the /28), and to add the interface to Kea's interfaces by hand; the owner then enters the identifier (`optN`) OPNsense gave it. The worker checks it with a read the key can make, the assignments or else the interfaces overview, and never writes on this path; if the key can read neither, it takes the identifier as entered, and the tenant says it wasn't checked. "Try again" repeats the assignment over the API, for when the owner has since granted the privilege. If only adding the interface to Kea's list is refused, the interface is already assigned, and the hand step is Kea's alone.

**The OPNsense key** needs the assignment privilege: **Interfaces: Assignments** (`page-interfaces-assignnetworkports`) alone was enough for `add_item`, `set_item`, `del_item` and `reconfigure` in the spike (2026-12-11). That privilege could reassign any interface, including LAN, so the plan refuses any change to an interface not described `t_<tenant>`. The lock-out guard refuses a change that would cut the console's network from OPNsense's API, GitHub or the state bucket.

### 6. One ESXi privilege, on its own account

The owner chose (2026-12-08) to let the console create port groups, which needs `Host.Config.Network`, and made a separate account for it the same day (`op-works-net`, role `op-works-network`, only that privilege, granted on the host). That privilege covers the whole host: it could change a legacy port group's VLAN or a vSwitch's security settings.

**Its own account.** The owner's `op-works-net` account holds only what port groups need. A new integration for it (proposed) is opened only for the host-level root's runs (`tf-config/projects/host/`, its own state, proposed), as the OPNsense key is opened only for the network project's. The VM account's check still refuses everything under `Host.Config.*`, so no VM project's run can touch networking. Terraform manages only port groups named `t_`; the legacy ones are never in its state.

### 7. DHCP: Kea on every interface

The provider manages Kea DHCPv4 subnets and reservations, but not ISC, so tenant interfaces use Kea.

**Amended 2026-12-11.** The spike found Kea and ISC can't run together on this firewall: ISC's dhcpd listens on `*:67`, so Kea fails to open its socket ("Address already in use") whichever interfaces each serves. ISC is also end of life in OPNsense and is removed in 27.7 (July 2027). The owner chose (2026-12-11) to move every interface to Kea: protected, public, private, cameras and Wi-Fi.

- **Before the first tenant.** The move is its own issue (DHCP-KEA), done in one window with a rollback, and it blocks ACCESS-SEGMENTS.
- **By hand, not Terraform (proposed).** Kea for the existing interfaces is set up in that window and stays outside Terraform, like the interfaces themselves. Only tenant subnets are generated.
- **Kea's interface list.** A tenant's interface also joins Kea's list of interfaces it serves. The list is one setting that also holds the hand-made interfaces, so the worker reads it, adds or removes only the tenant's `t_<tenant>` interface, and writes it back; it never replaces the list.
- **Clients matched by MAC address (owner, 2026-12-21).** Tenant subnets have client-ID matching off (`match_client_id = false`), as the hand-made subnets do, so a rebuilt instance, which keeps its static MAC address but may send a new client ID, keeps its lease (KEA-MATCH-MAC).
- **Options written out, not collected.** Tenant subnets have `auto_collect` off, and the module writes the gateway, DNS and time server clients get, all the tenant's gateway. With it on, which is the provider's default, saving Kea's settings, as the worker does for each new tenant, makes OPNsense fill in those options and the firewall's domain name, so every later plan took them out again. A tenant's network gives out no domain name (KEA-MATCH-MAC).

### 8. Uplink tagging

OPNsense is a separate box, so the ESXi host's uplink to it, and any switch in between, must carry every tenant VLAN ID.

**The path (spike, 2026-12-11).** Protected's port groups on vSwitch0 go out vmnic0 to a Cisco CBS250 switch (`switch2`), port GE8, then GE10 to OPNsense's `igb1`. The switch drops a VLAN ID it doesn't know, so each posture's whole range is created on the switch and allowed on both ports once, ahead of any tenant. The owner did this for 2701–2799 (GE8 a trunk with native VLAN 1; GE10 carrying 70, 140 and 2701–2799). Adding the VLAN devices didn't reset `igb1` or drop anything else (owner). OPNsense's VLAN hardware filtering stays on.

**Public and private** are direct cables from their own vSwitch and NIC to OPNsense's `igb2` and `igb3` (owner, 2026-12-11), so their VLANs need only a port group and a VLAN device, nothing on the switch.

## Rejected

- **Firewall rules inside VMs or Docker driven by grants:** the owner's antipattern.
- **One VLAN per project on each network:** a tenant mixing postures needs a VLAN per tier, so three interfaces per project for no benefit.
- **Automating assignment over SSH or a custom module on the firewall:** that gives the worker root-level access. 26.7's API makes it unnecessary.
- **Port groups by hand:** the owner preferred granting the privilege.
- **Widening the legacy interfaces to cover a pool:** a pool is an alias, not an interface. Each tenant has its own /28 interface.

## Consequences

- Image build and test-boot VMs share the legacy protected /24 with the console and lb until they move, unfiltered by OPNsense (owner, 2026-12-08). Accepted for now: they are short-lived, run only op-works' own images, and the console host's static nftables accepts only SSH and declared ports. An `images` tenant on protected, with one grant to the preseed server, would wall them off like the runner.
- At most 99 tenants per posture, set by its VLAN range (section 2).
- At most 13 VMs per tenant. A larger tenant takes a second /28 later, by its own decision.
- A posture change, or a move from legacy, gives VMs new addresses.
- No manual step per tenant on the homelab's OPNsense (26.7.7); the hand-step fallback stays for an API refusal.
- The rule list grows with tenants. Rules sit on the source tenant's interface, and posture rules use the pool aliases, which keeps it readable.
- The runner becomes its own `ci` tenant on protected, walled off from the console and lb (proposed).
