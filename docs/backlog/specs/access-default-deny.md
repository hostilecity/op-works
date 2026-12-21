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

## Status (audit against main, 2026-12-21)

- **Done for tenants:**
  - Every tenant interface ends with a block of the rest (`modules/tenant`, sequence 9000).
  - Only public tenants have web egress (ADR 0024). Protected and private tenants reach out only through rules.
  - The baseline is in the network project (`tenant_baseline`, `tenant_management`).
  - Enforcement between tenants is OPNsense's alone (OQ-9).
- **Not built:** the switch-over for the legacy /24s (`lan`, `opt1`, `opt2`), meaning the baseline and a final block on them, a change kind whose plan lists every flow still allowed, and the lock-out guard.
- **Needs the owner:** the check between two tenants' VMs, which needs a second tenant (as AC-6.5 does under ACCESS-SEGMENTS).

## Open questions for the owner

- **Is a legacy switch-over still worth building?** ADR 0023 empties the legacy tenants (CONSOLE-MOVE, LEGACY-TENANT-MOVES) and LEGACY-REMOVAL retires their /24s, and FIREWALL-CLEANUP removes the hand-made rules. So the owner may decide instead that the legacy /24s are retired by emptying them. If so, record that decision here; this issue then closes once the tenant check is recorded. If not, the switch-over is built before the console and lb leave the protected /24.
- **The Ubuntu Pro egress alias** that `ubi-pro.md` expects from this issue. It either stays here or moves to UBI-PRO.
