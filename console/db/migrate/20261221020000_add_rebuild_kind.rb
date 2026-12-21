# Rebuild an instance on the current image, volumes kept (VOLUME-REBUILD, ADR 0017): one more change kind, rebuild.
class AddRebuildKind < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list volume_add volume_attach volume_grow
                    volume_delete].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "rebuild" ].freeze

  def up = kinds(KINDS_AFTER)

  # Refused while any rebuild is recorded: change records are history, never deleted to roll back.
  def down
    raise ActiveRecord::IrreversibleMigration, "change_requests holds rebuilds: they are history and stay" if select_value("SELECT count(*) FROM change_requests WHERE kind = 'rebuild'").to_i.positive?

    kinds(KINDS_BEFORE)
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
