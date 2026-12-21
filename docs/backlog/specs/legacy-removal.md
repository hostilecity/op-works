# LEGACY-REMOVAL: remove every legacy reference once the last legacy tenant is deleted

Implementation details for the GitHub issue with this key. Requirements: FR-6.7, FR-S.7. Decision: the owner, 2026-12-16: "we will eventually delete all references to legacy, all of it." The legacy tenants (the four former projects, TENANT-RENAME, ADR 0023 point 7) are emptied by moves (TENANT-MOVE) and deleted one by one (LEGACY-TENANT-DELETE); once none is left, nothing in the repository should still know about them.

**Start when the last legacy root is deleted**: `tf-config/projects/` holds only `network` and `host`, and every legacy tenant row is marked deleted. Until then, legacy code stays, and the stopgap is `deleted_legacy_tenants` in `console/config/console.yml`, one name per deletion. CONSOLE-MOVE (the console's own VM) and LEGACY-TENANT-MOVES (fleet, sandbox, security and lb, and deleting `legacy/fleet`, `legacy/homealert` and `legacy/platform`) empty the legacy roots, so they block it.

## Scope

Where legacy lives today (`grep -ril legacy` on 2026-12-16), each to remove or reword:

- **Console models and config.** `Tenant::LEGACY_NAMES`, `legacy_names`, `ensure_legacy!`, `legacy_row!`, the `legacy` column and legacy keys (`legacy/<name>`, `Tenants::Roots.key_for(..., legacy: true)`, `key_at`'s projects/ branch), `Tenants.check_roots!` and `check_rows!`, `db/seeds.rb`'s legacy rows, `deleted_legacy_tenants`, `console_vm`'s legacy tenant, `imported_instances` and `imported_os`, and the legacy `networks:` in `console.yml`. In `app/models`: `tenant.rb`, `tenants.rb`, `tenants/roots.rb`, `legacy_tenant_deletion.rb`, `move_request.rb`, `vm_request.rb`, `access_request.rb`, `access_rules.rb`, `access_posture.rb`, `tenant_access.rb`, `tenant_page.rb`, `tenant_deletion.rb`, `tenant_root_request.rb`, `instance.rb`, `change_request.rb`, `root_hold.rb`, `run.rb`, `run_list.rb`, `integrations/catalog.rb`.
- **Console services and jobs.** `Generated::Writer`'s legacy-root delete path, `Generated::InstanceFile`'s legacy networks, `Generated::AccessFile`'s legacy sources, `Generated::TenantRoot`'s and `Generated::TenantsFile`'s legacy checks, `Runs::TerraformWork`, `Runs::TerraformLock`, `Runs::TerraformPlan`, `Runs::Parameters`, the plan, propose and apply jobs' legacy roots and the state bucket check's `projects/` prefix.
- **Console UI.** `LegacyTenantsController` and its routes, the read-only legacy screens (the Legacy tag, Move VMs out, the Delete card `_legacy_delete`, `tenants/deleted`), the move flow's legacy source (`instances/_move`, `change_requests/_move`), the access drawers' legacy network sources, `tenant_networks/new`, Request VM's legacy refusals, helpers (`tenants_helper`, `access_helper`, `instances_helper`, `audit_helper`, `needs_you_helper`, `application_helper`), `posture_preview_controller.js`, `old_paths_controller.rb` and the legacy styles in `application.css`. Audit entries and runs that name a deleted legacy tenant keep their stored text.
- **Database.** A migration drops the legacy rows (or keeps them as plain deleted rows) and the `legacy` column, after `Instance`, `ChangeRequest` and `Run` rows that name a legacy key are settled. Earlier migrations stay as they are.
- **Terraform.** `tf-config/projects/` keeps only `network` and `host`. The access module's legacy source paths (`network_interfaces`, the legacy /24 and legacy-VM grant sources in `modules/access/variables.tf`), `networks.auto.tfvars`' legacy networks, `projects/network/tenants.tf`'s legacy notes, `modules/placement`'s legacy port groups and `network_ids`, `modules/tenant`, `tf-config/bin/tf`'s projects/ roots and the test roots (`test-moves/source`, `test-tenants/firewall`) that model a legacy source.
- **Ansible and CI.** `ansible/inventory.py`'s `projects/` scan and `tenant_legacy_*` groups, and its tests. `console-ci.yml` and `infra-ci.yml` path filters and validate loops over `tf-config/projects/*`. `images/debian13.pkr.hcl`'s legacy note.
- **Docs.** `README.md`'s legacy roots, the runbooks (`console-setup`, `move-console-to-tenant`, `runner-vms`, `tenant-move-spike`, `tenant-spike`), and amendments to ADR 0021 and ADR 0023 noting legacy retired. Other ADRs (0004, 0010, 0014, 0016, 0022) and `docs/requirements.md` are history: they keep their text.
- **OPNsense and ESXi.** The legacy /24s, their port groups and the `reserved:` entries for them in `console.yml` go only once nothing is on them; whatever is made by hand is the owner's to remove, and this issue lists it for them.

## Edge cases

- **The console's own VM** moves out of legacy/platform by CONSOLE-MOVE (the owner, following CONSOLE-MOVE-RUNBOOK's runbook) before platform can be deleted, so it's done before this starts.
- **A deployed console whose database still has legacy rows:** the migration settles them; boot no longer checks legacy roots.

## Test notes

- Specs that build legacy layouts (tmpdir repos, stubbed config) go with the code they test; no spec asserts on which tenants or VMs main has.
- `grep -ril legacy console/ tf-config/ ansible/ images/ .github/ docs/` finds nothing outside `console/db/migrate/`, `docs/decisions/` and the backlog's history.
