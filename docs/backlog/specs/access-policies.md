# ACCESS-POLICIES: expose ports, grant and revoke access through change requests

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.2, FR-6.3, AC-6.1, AC-6.3). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md).

## Scope

- **Model.**
  - An exposure is an instance, a name (an identifier) and ports, which are one or more ports or ranges, each with tcp or udp.
  - A grant is an exposure plus a source: an instance, a network, or the internet.
  - Both live in git, in one generated file per exposing instance, `tf-config/projects/network/access_<name>.tf`, which has the generated header and checksum.
- **Rendering.**
  - Each instance is a host alias of its DNS name, and each exposure's ports are a port alias.
  - An instance or network grant is a filter rule on the source's network interface, passing from the source to the target alias and ports.
  - An internet grant is a destination NAT on WAN with its linked rule.
  - Aliases are named `opw_…` and rules described `opw …` (as built; ADR 0016's note on naming replaces the `op-works:` prefix first planned).
- **Sources after tenants.** Once ACCESS-SEGMENTS lands, grant sources become a tenant, a legacy network or the internet (ADR 0021); instance sources remain for legacy VMs.
- **Change requests.** New kinds `expose`, `grant` and `revoke`, each with plan, approval with a fresh second factor (FR-S.2), and apply from main. Retiring an instance also removes its access file in the same change.
- **Instance page.** Per ACCESS-MOCKUPS: what it exposes, who may reach it, and the forms.
- **Same network.** Traffic within one network doesn't cross OPNsense. A grant whose source and target are on the same network says the firewall can't enforce it, and asks for a yes before going ahead. (After ACCESS-SEGMENTS each project is a tenant with its own VLAN: a grant inside one tenant adds no rule, one between tenants is enforced by OPNsense, and this warning stays only for legacy networks, ADR 0021.)

## Acceptance criteria

- [ ] Granting a VM on private access to a port on a VM on protected lets it connect, and revoking it blocks it again (AC-6.1).
- [ ] An internet grant is a port forward from the WAN address; retiring a VM removes its exposures and grants in the same change (AC-6.3).
