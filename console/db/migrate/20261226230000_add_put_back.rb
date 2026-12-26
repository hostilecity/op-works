# Put it back (APPLY-MAIN, FR-1.2, FR-S.2): one more change kind, put_back, which applies main as it is; the root that must be
# put back before a stopped change can be tried again (put_back_root); and what differs in a tenant's root outside its
# instances, as its last plan found it (tenants.drift, as instances.drift).
class AddPutBack < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list volume_add volume_attach volume_grow
                    volume_delete rebuild rename volume_detach].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "put_back" ].freeze

  def up
    add_column :change_requests, :put_back_root, :string, limit: 64
    add_column :tenants, :drift, :jsonb, null: false, default: []
    add_check_constraint :tenants, "jsonb_typeof(drift) = 'array'", name: "tenants_drift_is_array"
    kinds(KINDS_AFTER)
  end

  # Refused while one is recorded: change records are history, never deleted to roll back.
  def down
    raise ActiveRecord::IrreversibleMigration, "change_requests holds put_back changes: they are history and stay" if select_value("SELECT count(*) FROM change_requests WHERE kind = 'put_back'").to_i.positive?

    kinds(KINDS_BEFORE)
    remove_check_constraint :tenants, name: "tenants_drift_is_array"
    remove_column :tenants, :drift
    remove_column :change_requests, :put_back_root
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
