# LEGACY-TENANT-DELETE: delete an emptied legacy tenant and its root

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-S.7, FR-2.4. Decision: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), points 2 and 3 (owner, 2026-12-13): an emptied legacy tenant can be deleted, which removes its root. The owner allowed this on 2026-12-13 as ADR 0004's one exception: the console may delete the whole root folder, hand-written files included, only when its state is empty, and only through a reviewed pull request that the owner approves.

Mockup: `docs/mockups/console/tenant-legacy.html` (the Delete card, refused while VMs remain, and its empty state).

## Scope

- **The Delete card** on a legacy tenant's page, at the foot of the VMs tab, confirmed by typing the tenant's name. It's refused, with the first reason that applies, while:
  - any current instance is in the tenant: "fleet (Legacy) still has sandbox: move or retire it first.";
  - a change on its root is pending, or a move holds its root;
  - its root's state holds a resource. A worker `plan` run, which also runs `terraform state list` under the root's lock, records the count on the tenant. The card shows when it was checked and offers "Check again".
  - its last plan isn't "No changes";
  - its folder holds an `instance_*`, `import_*` or `removed_*` file on main;
  - its `providers.tf` still passes a mapped tenant's port group (TENANT-RENAME): that line goes in a reviewed hand edit first;
  - it's `console_vm`'s tenant (platform, until CONSOLE-MOVE-RUNBOOK's move).
- **The change** (`kind: tenant_root`, step `delete`) deletes every file under `tf-config/projects/<name>/` in one commit: `backend.tf`, `providers.tf`, `variables.tf`, `README.md`, and `spike.tf` in platform. It's the one change that removes hand-written files, and it removes the folder whole, never editing a file in it (ADR 0023, amending ADR 0004). `Generated::Writer` allows this path only for this kind, and only for a legacy tenant whose checks above pass again under the request lock.
- **The plan** is the root's plan on the change's commit's parent: it must be "No changes" with an empty state.
- **The approval** is the owner's, with a second factor, like any change; the state check runs again under the root's lock at approval and at merge. The change has nothing to apply: on merge it's marked applied, and the tenant row gets `deleted_at`.
- **After deletion:**
  - Tenants hides deleted rows; a "Show deleted" link lists them.
  - Runs, changes, audit entries and alerts keep showing "fleet (Legacy)".
  - `/tenants/legacy/fleet` shows a short page: deleted, when, by which change.
  - The state object `projects/<name>/default.tfstate` stays in the bucket (empty). The page says the owner may delete it by hand.
  - `ansible/inventory.py` and the boot check skip deleted rows.
- **Docs.** `README.md`'s Terraform commands stop listing the deleted root. `docs/requirements.md` FR-S.7's list of legacy tenants doesn't change: it says which existed.

## Edge cases

- **platform's `spike.tf`** declares spike VMs only when `spike_image_ovf` is set. With it null, the state is empty and the root can go.
- **A legacy root edited by hand on main** since the last plan: the change's plan runs on its own parent commit, so it plans what's there.
- **Two legacy tenants deleted one after another:** independent roots, so no ordering. One change per tenant.

## Test notes

- Request specs for each refusal, and the empty state's card.
- A `Generated::Writer` spec: the delete kind may remove only that folder, only whole, and only for a legacy tenant. Any other kind removing a hand-written file is refused.
- On the homelab: delete `legacy/homealert` once `security` has moved, and record the empty plan and the row's deleted page.
