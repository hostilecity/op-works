# LEGACY-TENANT-MOVES: move the remaining legacy instances into tenants and empty the legacy roots

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.7, FR-S.7). Decisions: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md) section 4 and [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md) (owner, 2026-12-08, 2026-12-12 and 2026-12-13): every VM on a legacy /24 moves into a new tenant, and an emptied legacy tenant is deleted with its root. [ADR 0024](../../decisions/0024-tenant-postures-explicit-egress.md) gives the postures.

LEGACY-REMOVAL (#308) starts only when the last legacy root is deleted. This issue empties what is left. The console's own VM is CONSOLE-MOVE's work.

**Done by 2026-12-22:** `fleet` is in tenant `fleet-security` and `security` in tenant `homealert`, both public. `sandbox` is retired. `legacy/shadetree`, `legacy/homealert` and `legacy/fleet` are deleted with their roots.

## What is left on the legacy /24s (main, 2026-12-23)

`legacy/platform` (`tf-config/projects/platform`), on the protected /24:

- `console` (CONSOLE-MOVE);
- `lb`: cloudflared, and Deploy's runner until #50;
- `spike.tf` (Phase 0 spike VMs, off by default).

The network root's legacy parts:

- `tenant_management` still lists `legacy_protected`, the legacy protected /24;
- the rules in `access_tenant_shadetree.tf` whose source is `lb`, a VM on a legacy /24 ("cloudflared on lb");
- `network_interfaces`, the legacy interfaces.

`network_interfaces` and the legacy networks themselves go in LEGACY-REMOVAL.

Outside Terraform, Packer's image builds and test boots also run on the legacy protected /24 (ADR 0021 section 4).

## Scope

The console already has everything this needs: create a tenant (TENANT-CREATE), Move (TENANT-MOVE), the tenant Access tab (ACCESS-PORTS) and Delete for an emptied legacy tenant (LEGACY-TENANT-DELETE). This issue is operations, not code. A pull request is needed only for a gap that a move turns up.

1. **Create the tenants:** a public one each for lb and the runner, and a protected one for image builds (below, "Decided"). The owner makes them.
2. **Move `lb`,** only after CONSOLE-MOVE, because the console's runbook needs lb still on the legacy protected /24 while the console moves.
   - The console's tenant must expose HTTPS and allow lb's new tenant on it.
   - The Move refuses a VM that is the instance source of grants on other VMs (TENANT-MOVE). So first, tenant shadetree's rule from `lb` is replaced by one from lb's new tenant.
   - From the legacy /24, lb reaches every other app through that /24's "allow LAN to any" rule. From its own tenant it needs an inbound rule on each app behind the tunnel. Add them all before the move, and check each app afterwards.
3. **The deploy runner** is requested into its tenant (OPS-RUNNER-VM, #50; `docs/runbooks/runner-vms.md`), and lb's is removed. **Image builds and test boots** go to theirs once it allows what they need.
4. **Delete** `legacy/platform` once it is empty (LEGACY-TENANT-DELETE). `spike.tf` creates nothing while `spike_image_ovf` is null, so `legacy/platform`'s state can be empty with the file still there, and the whole-root delete removes it.
5. **Take `legacy_protected` out of `tenant_management`.** This is possible only once the console, lb, the runner and image builds have all left that /24. Point it at where the worker and runner now are (hand-written, applied from a laptop, as CONSOLE-MOVE's runbook step 3).

## To record

Record these in the issue while the moves are under way. The moves already create tenants and change rules, so they're a natural moment for both checks. They close AC-6.1 and AC-6.3 in `docs/requirements.md`, which were built but never checked live (audit of 2026-12-21).

- **AC-6.1, revoke blocks.**
  - A VM in a private tenant is granted a port on a VM in a protected tenant, and it connects. The change's pull request shows the rule.
  - Then the rule is removed through a change and applied, and the same connection is blocked.
  - A scratch VM and tenant are fine for this.
  - Record the commands and their output (no secrets).
- **AC-6.3, retire leaves no plan.**
  - Retire a VM that a tenant rule targets: a scratch VM, or one that the moves make redundant.
  - Apply the retire and the rules change opened beside it.
  - Then Plan the network project. It must show "No changes."
  - Record the plan's summary.

## Edge cases

- **Refusals a move can meet** (TENANT-MOVE's spec): a powered-off VM, a static address, persistent volumes the VM owns, a grant the target's posture refuses, or an open change on any of the roots. Check each VM before its window.
- **Addresses held by hand.** Moving lb gives it a new address. `TRUSTED_PROXIES` in the console's deploy settings names the old one, and so may OPNsense aliases the owner made.
- **The legacy /24's hand-made rules.** A VM moved into a protected or private tenant loses the legacy /24's hand-made web egress. This is the Move card's warning. FIREWALL-CLEANUP (#277) removes those rules only after these moves, or keeps them until then.

## Decided

The owner, 2026-12-23, offered a public tenant each for lb and the runner and a protected one for image builds: "ill do that".

## Open questions for the owner

1. **The three tenants' names,** and when each move happens.
2. **lb: moved as it is, or replaced?** A new instance with the console's Cloudflare Tunnel service could take its place. lb's own cloudflared isn't managed by the console.
3. **Shadetree's own runner,** if lb still runs one: where it goes.
