# ADR 0021: Tenants: each project is one VLAN with one /28, filtered only by OPNsense

- Status: Proposed (owner's direction of 2026-12-08)
- Decision issue: DEC-21 (ACCESS-SEGMENTS-SPIKE)
- Requirements: `FR-6.7`, `FR-6.6`, `FR-6.3`, `FR-6.4`, `NFR-1`, `AC-6.5`
- Amends: [ADR 0016](0016-access-policies-in-opnsense.md) (addresses, grant sources and same-network grants); NFR-1 and P1-INTEGRATIONS' ESXi privilege check (one host-network privilege)
- Supersedes: the "one segment per project on each network" amendment of ADR 0016 made earlier on 2026-12-08

## Context

The owner wants every flow between VMs filtered by OPNsense and nothing else. No firewall rules inside VMs or Docker are generated from grants; the owner calls that an antipattern. The images' static nftables baseline stays as it is. Traffic between two VMs on one subnet never reaches OPNsense, and a standalone ESXi host's standard vSwitch can't isolate ports: private VLANs need vCenter's distributed switch. So isolation has to come from giving groups of VMs their own VLANs.

Today the homelab has three /24 interfaces on OPNsense: public `10.28.0.0/24`, protected `10.27.0.0/24` and private `10.29.0.0/24`. OPNsense is a separate box, reached over the ESXi host's uplink. Its interfaces use the legacy ISC DHCP server. The owner confirmed (2026-12-08) that the rest of `10.27.0.0/16`, `10.28.0.0/16` and `10.29.0.0/16` is free everywhere.

The owner proposed (2026-12-08): creating a project creates a VLAN; existing projects stay in a legacy VLAN until migrated by editing the VM; access rules apply to the VLAN, not the VM; and the VLAN-plus-project is called a tenant.

## Decision

### 1. A tenant is a project with one VLAN, one /28 and one posture

The console calls a project a tenant. Terraform paths and code keep `projects/` and `project`, since renaming state folders only adds risk.

Each tenant has:

- **One VLAN:** an ESXi port group with its VLAN ID, and an OPNsense VLAN interface.
- **One /28:** 16 addresses. OPNsense's gateway takes the first usable one, so 13 are left for VMs.
- **One posture:** public, protected or private. Changing it means moving the tenant's VMs to a /28 in another pool.

VMs in one tenant reach each other freely; the tenant is the trust boundary. Everything between tenants crosses OPNsense.

### 2. Postures are address pools

| Posture | Pool | Legacy VLAN | Tenant /28s from |
|---|---|---|---|
| Public | `10.28.0.0/16` | `10.28.0.0/24` | `10.28.1.0/24`, then `.2.0/24`, … |
| Protected | `10.27.0.0/16` | `10.27.0.0/24` | `10.27.1.0/24`, then `.2.0/24`, … |
| Private | `10.29.0.0/16` | `10.29.0.0/24` | `10.29.1.0/24`, then `.2.0/24`, … |

Each /24 holds 16 tenants and each pool holds 4,080 beyond its legacy /24, so the scheme never needs renumbering. The pools and the VLAN ID range are set in `config/console.yml`; the console allocates the next free /28 and VLAN ID. Each pool is also an OPNsense alias, so a posture's default rule is written once.

A posture decides which grant sources a tenant's exposures may accept:

- **Public:** other tenants, the legacy networks and the internet (port forwards). lb's tunnel reaches a public tenant by an ordinary grant from the platform tenant.
- **Protected:** other tenants and the legacy networks, never the internet.
- **Private:** nothing inbound from other tenants; outbound grants and the baseline only.

### 3. Grants come from tenants and go to a VM's exposure

- **Source:** a tenant (its /28), a legacy network (its /24) or the internet. A single VM as a source is dropped for tenants: inside a VLAN any VM can take another's address, so OPNsense can't tell them apart.
- **Target:** a specific VM's exposure (`shadetree-db 5432/tcp`), by its host alias as today (FR-6.4). The target sits on another VLAN, so OPNsense can enforce the port.
- **The rule** sits on the source tenant's interface.
- **A grant inside one tenant** adds no rule; the form says the tenant already allows it. A grant between two VMs on one legacy network still can't be enforced, and still asks for a yes.

### 4. Legacy VLANs, and migrating by editing the VM

- **Legacy stays.** The three existing interfaces and port groups stay as the legacy VLANs. Existing projects are marked legacy and keep working unchanged.
- **Platform keeps protected's /24 as its own VLAN.** The console and lb never move, and the console never re-networks itself. The protected legacy VLAN becomes the platform tenant's.
- **Moving a VM is an edit.** "Move to its tenant's VLAN" is a change on the VM's page: an in-place network change in Terraform, and a new address from the tenant's DHCP after a reboot. DNS and the OPNsense host alias follow the name. The change request lists everything that may hold the old address.
- **A legacy VLAN is retired** by the owner once it is empty. Private's is empty today.

### 5. Creating a tenant is one change request with one hand step

OPNsense's API can create a VLAN device but has no endpoint to assign it as an interface. The tools that automate assignment do it over SSH or with a custom PHP module on the firewall. That would give the worker root-level access to OPNsense, so it is not done. The change request runs:

1. **Terraform:** the ESXi port group with the tenant's VLAN ID, and the OPNsense VLAN device on the uplink's parent interface.
2. **Pause for the owner:** in Interfaces → Assignments, add the VLAN device as `t_<tenant>`, enable it, and set the gateway address on the /28. The plan shows the exact names and addresses.
3. **Verify:** the worker reads the interface over the API and refuses to continue until it exists, is enabled and has the right address.
4. **Terraform:** Kea DHCP for the /28, the tenant's alias, its posture rules and the baseline, then the first VM.

If OPNsense adds an assignment API later, step 2 becomes Terraform, and nothing else changes.

### 6. The console's ESXi role gains one privilege

Creating port groups needs `Host.Config.Network`. The owner chose (2026-12-08) to grant it rather than create port groups by hand. The ESXi integration's check then allows exactly that privilege under `Host.Config.*` and still refuses the rest. Terraform only touches port groups whose names start with `t_`; the legacy port groups are never in its state.

### 7. DHCP moves to Kea for tenants

The provider manages Kea DHCPv4 subnets and reservations, but not ISC, and ISC is OPNsense's legacy server. Tenant interfaces use Kea. The spike checks whether Kea on tenant interfaces can run beside ISC on the legacy ones. If not, the owner moves the legacy interfaces to Kea first, by a runbook.

### 8. Uplink tagging

OPNsense is a separate box, so every tenant's VLAN ID must be carried on the ESXi host's uplink to it, through any switch in between. The VLAN ID range is trunked once, when the first tenant is made; the spike records the path.

## Rejected

- **Firewall rules inside VMs or Docker** driven by grants: the owner's antipattern.
- **One VLAN per project on each network:** a tenant mixing postures needs one VLAN per tier, and three interfaces per project for no benefit.
- **Automating interface assignment over SSH or a custom API module:** root on the firewall for the worker.
- **Port groups by hand:** the owner preferred granting one narrow privilege.
- **Widening the legacy interfaces to /16:** the /16 is a pool and an alias. Each tenant has its own /28 interface.

## Consequences

- At most 13 VMs per tenant. A larger tenant takes a second /28 later, by its own decision.
- A posture change, or a move from legacy, gives VMs new addresses.
- One manual minute per new tenant until OPNsense has an assignment API.
- Interface-per-tenant means OPNsense's rule list grows with tenants. Rules sit on the source tenant's interface, and posture rules use the pool aliases, which keeps it readable.
- The runner (`runner-vms.md`) becomes its own `ci` tenant on protected, so it is walled off from the console and lb.
