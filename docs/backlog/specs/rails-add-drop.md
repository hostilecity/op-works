# RAILS-ADD-DROP: add a rail, or drop an empty one

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md). The screens, the owner's answers and what must be tried on the homelab are in [TENANT-RAILS](tenant-rails.md). Approved by the owner on 2026-12-28; built (branch `rails-add-drop`).

## What it adds

- **Add a rail** and **Drop** on the tenant's Settings, with their approvals. Both lists say what opens or goes.
- Every refusal of ADR 0026 section 8, in the button's place.
- **A drop marks its rail when it is proposed:** nothing new goes onto it, and all is checked again before the merge.

## Done when

- A one-rail tenant gets a second rail with no change planned for its first, its instances or its state addresses.
- A rail is dropped and made again, and its VLAN and /28 are free in between. The rail with the bare key too.
- One with an instance, one that another tenant's rule comes from, and the last one can't be dropped. Nor can an instance be requested onto a rail whose drop is open.

## Built, and what differs

- **Each takes two approvals, as making and deleting a tenant do** (ADR 0026 section 8). Adding: its network, then its rules with what it opens. Dropping: its rules, then its network. The worker assigns or unassigns the interface in between.
- **A tenant from before keeps its first rail as it is.** Its key, its entry in the tenants file and its instances' files name no rail, and that means the rail with the tenant's name. Its root keeps `tenant_port_group` and gets `rail_port_groups` beside it. Once the added rail is dropped again, its files are what they were.
- **A drop is marked** as the rail's state, under the request lock. It is looked at again when its change is prepared, and before the merge. Rejected or refused before the first merge, the rail stays with its rules.
- **An instance whose rail isn't known stops every drop:** one whose network or rail isn't read, or that was requested or moved there since the last plan. It says to refresh, or once a plan has looked, to name the rail in the instance's file or retire it. A rail that main never had is dropped all the same. Before each merge, the files of the tenant's root on main are looked at too.
- **A change goes on only while its rail still points to it.** One that stopped is ended when the rail is dropped, or when another takes its place, so it can't be planned again later. The same holds for the changes that make or delete a tenant.
- **From then on** no instance is requested onto it or moved to it, and no rule is made from it. No port of the tenant is exposed or closed until its first change is through: if that is rejected, the rail in front is back, and would have missed it.
- **A drop that stops later is gone on with** from the tenant's page, and the bell says so. So is one whose interface OPNsense won't unassign.
- **Another tenant's change meanwhile** writes the rail as main has it.
- **Its approval lists its own outbound rules.** The plan may delete those, what it reached behind it, and the rail's own things, and nothing else.
- **One is added at a time,** and none while another isn't ready.
