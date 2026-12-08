# ADR 0016: Access policies are OPNsense rules the console writes through Terraform

- Status: Proposed (owner decisions of 2026-12-06)
- Decision issue: DEC-16 (ACCESS-PROVIDER)
- Requirements: `FR-6.1`, `FR-6.2`, `FR-6.3`, `FR-6.4`, `FR-S.2`, `NFR-1`
- Amends: [ADR 0004](0004-generated-terraform-and-vm-module.md) and [ADR 0013](0013-console-owned-settings-file.md) (one more kind of generated file), [ADR 0003](0003-web-and-worker-split.md) (one more credential)

## Context

VMs sit on three networks, public, protected and private (#124), each a subnet behind OPNsense. Which VM may reach which is today a set of rules typed into OPNsense by hand, recorded nowhere in git. The owner wants the console to manage access: a VM **exposes** a port or a group of ports, and another VM, or a whole network, **requests access** to it. The internet may reach an exposure too, through a port forward. The console then configures OPNsense (owner, 2026-12-06).

ADR 0001 holds: the console changes infrastructure only through pull requests, and applies only merged main.

## Decision

- **Terraform, one more project.** A new root, `tf-config/projects/network/`, with its own state (ADR 0010), uses `browningluke/opnsense`, pinned to exactly 0.26.0 because it is pre-1.0 and upgraded by hand. It has filter rules, aliases and port forwards (`opnsense_firewall_nat_port_forward`). Port forwards use OPNsense's destination NAT API, which OPNsense has from 26.1, so internet grants need that version or later (OQ-8; the homelab's is 26.1 or later, confirmed 2026-12-08). The provider's hashes are committed in the project's lock file.
- **Generated files.** Exposures and access grants are one generated file per exposing instance: `tf-config/projects/network/access_<name>.tf`. It has the same header and checksum as instance files, and is written only through a change request (plan, approval with a fresh second factor, apply from main). The console never edits OPNsense outside a plan and apply.
- **Addresses by name.** Each VM is an OPNsense host alias of its DNS name (`<name>-vm.hostilecity.net`), which OPNsense keeps resolved, so a new DHCP address doesn't break a rule. Networks are OPNsense's own interface nets (`public`, `protected`, `private`). Amended 2026-12-08: once protected and private are split into one segment per project (ACCESS-SEGMENTS), rules sit on the source segment's interface, and a network grant's source is a generated alias of all that network's segments, regenerated when a segment is added.
- **Only its own rules.** The console manages only the rules and aliases it creates. They live in OPNsense's automation filter, which knows only rules created within it, and are named with an `op-works:` prefix. Hand-made rules, and the default between networks, stay the owner's and are never read or changed (owner, 2026-12-06).
- **The credential.** An OPNsense API key and secret go in a new integration (Settings, Integrations), sealed to the worker and opened only for the network project's runs (ADR 0003). It has rights to the firewall filter, aliases and NAT only.

Rejected:
- **The worker calling OPNsense's API directly** after approval: rules would live only in OPNsense and the audit log, not in git, which departs from ADR 0001 (owner, 2026-12-06).
- **Rules in each VM's own project:** one OPNsense, many states, and a rule between two projects would belong to neither.
- **Importing today's hand-made rules:** the owner keeps them by hand (2026-12-06).
- **Egress to OPNsense's aliases (owner, 2026-12-06).** An instance can also be allowed outbound to an alias the owner made in OPNsense, such as a URL table of Fastly's published ranges. The console lists those aliases read-only, as the worker last synced them, and refers to them by name. Making, changing and deleting them stays in OPNsense (FR-6.5).

## Consequences

- Access between VMs becomes reviewable in pull requests, and a VM's page can list what it exposes and who may reach it.
- A retired VM's exposures and grants must be removed in the same change, or the network project's plan keeps aliases of a name that no longer resolves.
- The OPNsense provider is pre-1.0; its schema may change on upgrade, so it is pinned and upgraded by hand.
- Rules within one subnet never cross OPNsense, so OPNsense alone can't separate VMs that share one. Amended 2026-12-08 (OQ-9): enforcement stays in OPNsense only, never firewall rules inside VMs or Docker driven by grants (the images' static nftables baseline is unchanged). Protected and private get one VLAN per project, so only VMs of the same project share a subnet and reach each other without a rule (FR-6.7, ACCESS-SEGMENTS).
