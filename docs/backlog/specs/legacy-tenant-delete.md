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

## As built

Decisions made where the spec was silent, for review with the pull request:

- **The change.** Kind `tenant_root`, whose one file entry is `{ "tenant_root" => { "tenant" => "legacy/<name>", "step" => "delete" } }`. Its root is the legacy tenant's own key, its `target_path` the folder, so the database's one-pending-change-per-file index allows one deletion per root. Title "Delete legacy tenant <name> and its root". Proposing it records `tenant.deleting` in the audit log; its apply records `tenant.deleted`.
- **The plan.** The propose run plans the root on main, the commit's parent, in a scratch copy of the checkout, so no Terraform file lands in the tree the commit is made from. It must be "No changes." with an empty prior state. The folder is then deleted file by file by `Generated::Writer#delete_root` and committed with `git add -- tf-config/projects/<name>`.
- **The state check.** `terraform state pull` with the state bucket's key alone, to a file read and removed, never logged. Every resource whose mode isn't `data` counts. No state object at all is an empty state; anything other than a version 4 state with a list of resources (a state edited by hand, say) fails the run rather than reading as empty. It runs under the root's lock at proposal and again in the apply, where the lock is held from the check through the merge.
- **The apply, before the merge.** The deletion's refusals again; main's folder must be the same git tree as on the approved plan's commit (`git rev-parse <commit>:<folder>`), since a file added or changed there since would be left behind by the merge, or conflict with it; then the folder's files, the port groups, the state and the plan again, and the plan's fingerprint must be the approved one. Any refusal leaves it unmerged, waiting again. Once merged it's applied and the tenant marked deleted in one transaction; if that fails, Plan again finds the folder gone from main and settles it.
- **At approval.** The web app checks the card's refusals again, under the request lock (`ChangeRequest#approve!`), with the change itself left out of what's pending on the root. It has no credentials, so it reads what the last worker run recorded.
- **What the card reads.** Every worker plan of a legacy root also reads its state under the root's lock and records, on the tenant: the managed resources' count, the folder's file names, the tenants whose port group its `providers.tf` passes (`var.tenants["<name>"]`), when, and the plan run (whose summary must be "No changes."). An apply holding the lock only skips that reading. The reading is stale once any change on the root, or moving out of it, is merged after it; Check again starts a plan of the root.
- **Refusals, in order:** VMs (instances, requests in, moves out), a change pending on the root, a move's hold, a run other than a plan on the root, an access file naming the tenant (a VM's of it, or a grant from it), services files or a backup policy main still has in its root, the console's VM (`console_vm` in `config/console.yml`), then the worker's reading (none, stale, a resource, a plan with changes, an `instance_`, `import_` or `removed_` file, a port group passed).
- **History stays.** Backup, service and size history, removed instance rows, runs, changes and audit entries keep the tenant's key; only services files and backup policies main still has refuse a deletion. A change keeps its root once that root's tenant is deleted: `ChangeRequest` checks its root only when it's made or its root changes.
- **The state object** `projects/<name>/default.tfstate` stays in the bucket, empty, as this spec says: the console never deletes state, which can't be undone. The deleted tenant's page names it (with the bucket, when the state bucket integration is set) and says the owner may delete it by hand.
- **Tenants** hides deleted rows and offers "Show deleted (N)", which lists them below with when and by which change. Lists' Tenant filters offer current tenants only.
- **Seeding and boot.** `Tenant.ensure_legacy!` seeds legacy rows only into a database with none, and only for the legacy roots still in the checkout (all four where there's none: the image, which seeds only a console's first database). A deleted legacy tenant keeps its row, so it is never seeded again. `Tenants.check_rows!` refuses boot only while a legacy root is there to seed and the table has no legacy row; `Tenants.check_roots!` checks current legacy tenants' folders only. `console_vm` and `imported_instances` in `config/console.yml` keep naming legacy keys: harmless once deleted.
- **Ansible and CI.** `ansible/inventory.py` reads the folders on main, so a deleted root's group is gone with its folder. Infra CI's validate loop globs the folders already; its Ansible step no longer edits `tf-config/projects/fleet/`'s services file by name, but the first services file it finds.
