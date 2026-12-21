# LEGACY-TENANT-MOVES: move the remaining legacy instances into tenants and empty the legacy roots

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.7, FR-S.7). Decisions: [ADR 0021](../../decisions/0021-tenants-one-vlan-each.md) section 4 and [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md) (owner, 2026-12-08, 2026-12-12 and 2026-12-13): every VM on a legacy /24 moves into a new tenant, and an emptied legacy tenant is deleted with its root. [ADR 0024](../../decisions/0024-tenant-postures-explicit-egress.md) gives the postures.

LEGACY-REMOVAL (#308) starts only when the last legacy root is deleted. On main (2026-12-21), only `legacy/shadetree` has been deleted (#290, #301). This issue empties the rest. The console's own VM is CONSOLE-MOVE's work.

## What is left on the legacy /24s (main, 2026-12-21)

| Legacy tenant | Root | Instances | Legacy /24 |
|---|---|---|---|
| `legacy/fleet` | `tf-config/projects/fleet` | `fleet`, `sandbox` | public |
| `legacy/homealert` | `tf-config/projects/homealert` | `security` | public |
| `legacy/platform` | `tf-config/projects/platform` | `console` (CONSOLE-MOVE), `lb`, and `spike.tf` (Phase 0 spike VMs, off by default) | protected |

The network root's legacy parts:

- `tenant_management` still lists `legacy_protected`, the legacy protected /24;
- the rules in `access_tenant_shadetree.tf` whose source is `lb`, a VM on a legacy /24 ("cloudflared on lb");
- `network_interfaces`, the legacy interfaces.

`network_interfaces` and the legacy networks themselves go in LEGACY-REMOVAL.

Outside Terraform, Packer's image builds and test boots also run on the legacy protected /24 (ADR 0021 section 4).

## Scope

The console already has everything this needs: create a tenant (TENANT-CREATE), Move (TENANT-MOVE), the tenant Access tab (ACCESS-PORTS) and Delete for an emptied legacy tenant (LEGACY-TENANT-DELETE). This issue is operations, not code. A pull request is needed only for a gap that a move turns up.

1. **Decide** (below, "Open questions"), and record the decisions here.
2. **Create the target tenants** the decisions name, each with its posture.
3. **For each VM:** apply its outbound rules in the target tenant first. A protected or private tenant has no web egress (ADR 0024 "Consequences" lists what a VM needs by what it runs). Then add the inbound rules its users need. Then Move it from its Settings tab, and check its apps and its fleet agent afterwards.
   - `fleet` and `sandbox`, then `security`: these can move at any time.
   - `lb`: only after CONSOLE-MOVE, because the console's runbook needs lb still on the legacy protected /24 while the console moves. Moving lb also needs the console's tenant to expose HTTPS and to allow lb's new place on it. The Move refuses a VM that is the instance source of grants on other VMs (TENANT-MOVE). So first, rules whose source is `lb` (such as tenant shadetree's) are changed to lb's target tenant as their source.
   - The deploy runner: if OPS-RUNNER-VM (#50) has made its own VM by then, it's requested into its tenant, or moved there. Otherwise it leaves with lb.
4. **Delete** `legacy/fleet`, `legacy/homealert` and `legacy/platform` once each is empty (LEGACY-TENANT-DELETE). `spike.tf` creates nothing while `spike_image_ovf` is null, so `legacy/platform`'s state can be empty with the file still there, and the whole-root delete removes it.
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
- **Addresses held by hand.** Moving fleet gives it a new address. OPNsense aliases that the owner made with its address, such as the console's `fleet_cmdb` outbound alias (CONSOLE-MOVE's runbook step 1), must be updated in OPNsense. Every fleet agent's route to fleet's agent API also changes. The same goes for security's and lb's addresses.
- **The legacy /24's hand-made rules.** A VM moved into a protected or private tenant loses the legacy /24's hand-made web egress. This is the Move card's warning. FIREWALL-CLEANUP (#277) removes those rules only after these moves, or keeps them until then.

## Open questions for the owner

None of these is decided. Each lists the choices that the docs already name.

1. **fleet and sandbox: which tenant or tenants, and which posture?** One tenant for both (it may be named `fleet`, like its legacy tenant), or a tenant each. Public keeps web egress and can take port forwards. Protected takes no internet inbound and needs an explicit outbound list. Private takes only protected tenants.
2. **security (homealert): which tenant and posture?** For example, a tenant named `homealert`, with the same posture choices.
3. **lb: which tenant?** Choices:
   - its own public tenant (ADR 0024 section 5, proposed, not decided);
   - a protected tenant;
   - the console's tenant. CONSOLE-MOVE's runbook gives the console a tenant of its own, so that its outbound reach is nobody else's.
4. **The runner: which tenant?** Choices:
   - its own public tenant (ADR 0024 section 5, proposed);
   - ADR 0021's protected `ci` tenant, which ADR 0024 section 5 proposes to replace;
   - the platform tenant on protected, as OPS-RUNNER-VM's spec still says.

   Also: does lb's move wait for OPS-RUNNER-VM (#50), or does the runner move with lb?
5. **Image builds and test boots: an `images` tenant?** ADR 0021 section 4 proposes an `images` tenant on protected, with one grant to the console's preseed port. Without it, builds stay on the legacy protected /24. Then that /24, its port group and `legacy_protected` can't go, and LEGACY-REMOVAL can't finish its OPNsense and ESXi part.
6. **ADR 0024 section 5.** Accept it as written (public tenants for lb and the runner), or record another decision. Either way, its status changes from proposed.
