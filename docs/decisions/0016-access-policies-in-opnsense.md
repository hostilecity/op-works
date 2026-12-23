# ADR 0016: Access policies are OPNsense rules the console writes through Terraform

- Status: Proposed (owner decisions of 2026-12-06); **"Generated files" and two consequences amended by ACCESS-PORTS** (owner's decisions of 2026-12-16; approved by the owner on 2026-12-16 (merged in pull requests #299 and #302; mockups #284)): one file per tenant, exposures in the console's database; **as-built note on naming** (below, "Only its own rules")
- Decision issue: DEC-16 (ACCESS-PROVIDER)
- Requirements: `FR-6.1`, `FR-6.2`, `FR-6.3`, `FR-6.4`, `FR-S.2`, `NFR-1`
- Amends: [ADR 0004](0004-generated-terraform-and-vm-module.md) and [ADR 0013](0013-console-owned-settings-file.md) (one more kind of generated file), [ADR 0003](0003-web-and-worker-split.md) (one more credential)

## Context

VMs sit on three networks, public, protected and private (#124), each a subnet behind OPNsense. Which VM may reach which is today a set of rules typed into OPNsense by hand, recorded nowhere in git. The owner wants the console to manage access: a VM **exposes** a port or a group of ports, and another VM, or a whole network, **requests access** to it. The internet may reach an exposure too, through a port forward. The console then configures OPNsense (owner, 2026-12-06).

ADR 0001 holds: the console changes infrastructure only through pull requests, and applies only merged main.

## Decision

- **Terraform, one more project.** A new root, `tf-config/projects/network/`, with its own state (ADR 0010), uses `browningluke/opnsense`, pinned to exactly 0.26.0 because it is pre-1.0 and upgraded by hand. It has filter rules, aliases and port forwards (`opnsense_firewall_nat_port_forward`). Port forwards use OPNsense's destination NAT API, which OPNsense has from 26.1, so internet grants need that version or later (OQ-8; the homelab runs 26.7.7, confirmed 2026-12-08). The provider's hashes are committed in the project's lock file.
- **Generated files.** Exposures and access grants are one generated file per exposing instance: `tf-config/projects/network/access_<name>.tf`. It has the same header and checksum as instance files, and is written only through a change request (plan, approval with a fresh second factor, apply from main). The console never edits OPNsense outside a plan and apply. (Amended by [ADR 0006](0006-operator-authentication.md), 2026-12-22: see FR-S.2 for when a new code is needed.)
- **Addresses by name.** Each VM is an OPNsense host alias of its DNS name (`<name>-vm.hostilecity.net`; without `-vm` for one requested since HOSTNAME-FIELD, 2026-12-23), which OPNsense keeps resolved, so a new DHCP address doesn't break a rule. Networks are OPNsense's own interface nets (`public`, `protected`, `private`). Amended 2026-12-08 by [ADR 0021](0021-tenants-one-vlan-each.md): each project becomes a tenant with its own VLAN and /28; grant sources are tenants, legacy networks or the internet, and rules sit on the source tenant's interface.
- **Only its own rules.** The console manages only the rules and aliases it creates. They live in OPNsense's automation filter, which knows only rules created within it, and are marked as the console's: aliases are named `opw_…` and rules are described `opw …` (as built, below; this ADR first said an `op-works:` prefix). Hand-made rules, and the default between networks, stay the owner's and are never read or changed (owner, 2026-12-06).
- **The credential.** An OPNsense API key and secret go in a new integration (Settings, Integrations), sealed to the worker and opened only for the network project's runs (ADR 0003). It has rights to the firewall filter, aliases and NAT only.

**As built: naming (2026-12-21).** The console's objects in OPNsense don't carry an `op-works:` prefix, as this ADR first said. They're marked this way, in `tf-config/modules/access`, `modules/tenant`, `modules/tenant_access` and the network project's `tenants.tf`:

- **Aliases** are named `opw_…`, because OPNsense allows only letters, digits and `_` in an alias name, under 32 characters: `opw_<vm>_<hash>` for a VM's host alias and port aliases (`Generated::AccessFile`, with a short hash where the name would be too long), and `opw_t_<tenant>` for a tenant's /28.
- **Rules and port forwards** are described `opw <name> …`: `opw <vm> …` for a legacy VM's file, `opw <tenant> rule …` for a tenant's rules, and `opw t_<tenant> …` for a tenant's posture and baseline rules.

The documents follow the code; the live objects aren't renamed. The alias sync (FR-6.5) and the egress checks leave out every `opw_` alias as the console's own.

Rejected:
- **The worker calling OPNsense's API directly** after approval: rules would live only in OPNsense and the audit log, not in git, which departs from ADR 0001 (owner, 2026-12-06).
- **Rules in each VM's own project:** one OPNsense, many states, and a rule between two projects would belong to neither.
- **Importing today's hand-made rules:** the owner keeps them by hand (2026-12-06).
- **Egress to OPNsense's aliases (owner, 2026-12-06).** An instance can also be allowed outbound to an alias the owner made in OPNsense, such as a URL table of Fastly's published ranges. The console lists those aliases read-only, as the worker last synced them, and refers to them by name. Making, changing and deleting them stays in OPNsense (FR-6.5).

- **Amended by ACCESS-PORTS (approved by the owner, 2026-12-16).** One generated file per tenant, `tf-config/projects/network/access_tenant_<name>.tf` (`modules/tenant_access`), instead of one per exposing instance. It holds the tenant's inbound rules, each a source and its targets (each one VM's exposed port, picked explicitly: no port-name or "every VM" target), and its outbound rules. A port is in the file only when a rule targets it, copied in with its VM's DNS name. Which ports a VM exposes is the console's database's ([ADR 0001](0001-git-is-the-source-of-truth.md)'s exception). Each target is its own filter, keyed by a stable id kept on edits, so adding or removing one target creates or destroys only its own; an internet target is a port forward with its own WAN port. A VM still on a legacy /24 keeps its `access_<name>.tf` (`modules/access`), read-only in the console. A tenant's VMs' files move into its file in one change per tenant, whose plan may only move objects (`moved` blocks from the old addresses, each grant keeping its id) and update them in place, never create or destroy a filter, NAT rule or alias.

## Consequences

- Access between VMs becomes reviewable in pull requests, and a VM's page can list what it exposes and who may reach it. Since ACCESS-PORTS, its Network card reads its exposed ports from the console and who reaches each from its tenant's rules.
- A retired VM's exposures and grants must go with it, or the network project's plan keeps aliases of a name that no longer resolves: a legacy VM's file is deleted in a change opened beside its retire. Since ACCESS-PORTS: retiring a VM in a tenant opens, beside the retire, a change of its tenant's file that takes it out of every rule's targets and removes a rule left with none; its exposed ports are deleted when the retire is applied (the run warns while that change isn't applied). A rule whose source was a retired legacy VM shows "Source gone" on the tenant's Access tab (ACCESS-PORTS part 2).
- The OPNsense provider is pre-1.0; its schema may change on upgrade, so it is pinned and upgraded by hand.
- Rules within one subnet never cross OPNsense, so OPNsense alone can't separate VMs that share one. Amended 2026-12-08 (OQ-9): enforcement is OPNsense only, and each project becomes a tenant with its own VLAN ([ADR 0021](0021-tenants-one-vlan-each.md)).
