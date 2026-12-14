# LEGACY-TENANT-DELETE (FR-6.7, FR-2.4, ADR 0023 points 2 and 3): an emptied legacy tenant is deleted in one change that
# removes its whole root folder.
#
# - The kind tenant_root: that change, whose one file entry is { "tenant_root" => { "tenant" => "legacy/<name>",
#   "step" => "delete" } }. Its root is the legacy tenant's own.
# - What a worker plan of a legacy root last found there, for its Delete card (the web app has no checkout): root_files,
#   the names of the files in its folder on main; root_port_groups, the tenants whose port group its providers.tf still
#   passes (var.tenants["<name>"]); and root_check_run_id, the plan run that looked. root_resources and root_checked_at
#   (TENANT-CREATE) hold its state's managed resources, read under the root's lock in the same run.
# - deleted_at only ever on a legacy row: a new tenant's row goes when its deletion is done.
class AddLegacyTenantDelete < ActiveRecord::Migration[8.1]
  KINDS = %w[request resize retire agent_version services access tenant move tidy revert].freeze

  def up
    add_column :tenants, :root_files, :jsonb
    add_column :tenants, :root_port_groups, :jsonb
    add_reference :tenants, :root_check_run, foreign_key: { to_table: :runs, on_delete: :nullify }
    add_check_constraint :tenants, "root_files IS NULL OR jsonb_typeof(root_files) = 'array'", name: "tenants_root_files_is_array"
    add_check_constraint :tenants, "root_port_groups IS NULL OR jsonb_typeof(root_port_groups) = 'array'", name: "tenants_root_port_groups_is_array"
    add_check_constraint :tenants, "deleted_at IS NULL OR legacy", name: "tenants_deleted_only_legacy"
    kinds(KINDS + %w[tenant_root])
  end

  def down
    execute("DELETE FROM change_requests WHERE kind = 'tenant_root'")
    kinds(KINDS)
    remove_check_constraint :tenants, name: "tenants_deleted_only_legacy"
    remove_check_constraint :tenants, name: "tenants_root_port_groups_is_array"
    remove_check_constraint :tenants, name: "tenants_root_files_is_array"
    remove_reference :tenants, :root_check_run, foreign_key: { to_table: :runs }
    remove_column :tenants, :root_port_groups
    remove_column :tenants, :root_files
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
