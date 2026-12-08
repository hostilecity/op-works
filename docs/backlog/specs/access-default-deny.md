# ACCESS-DEFAULT-DENY: default deny on protected and private, with a baseline

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.6, OQ-9). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md).

## Scope

- **Baseline.** Built by ACCESS-SEGMENTS (every tenant needs it from its first VM). This issue applies it to the legacy interfaces too before switching them over.
- **Switch-over, per network.** A change request whose plan lists every flow the grants and baseline allow on that network, then a block rule last on its interface. The owner removes OPNsense's hand-made pass rules for that network; the console never touches them.
- **Lock-out guard.** The plan refuses a switch that would cut the console VM from OPNsense's API, GitHub or the state bucket.
- **Tenants.** Enforced by OPNsense only (OQ-9); each project is a tenant with its own VLAN (ADR 0021, ACCESS-SEGMENTS). The switch-over puts the block rule last on each legacy interface; tenant interfaces get theirs when created. The baseline applies to every tenant and legacy interface.
- **Grant wording** (same tenant versus same legacy network) is ACCESS-SEGMENTS' work; this issue relies on it.

## Acceptance criteria

- [ ] After the switch, a VM on private reaches only what its grants, egress grants and the baseline allow.
- [ ] The console plans and applies the network project after its own network is switched.
