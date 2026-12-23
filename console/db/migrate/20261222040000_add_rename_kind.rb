# Rename an instance and its DNS name (INSTANCE-RENAME, FR-2.3): one more change kind, rename, with the name it renames from,
# what it knows of the names (rename_facts, RenameChange) and the last of its steps done.
class AddRenameKind < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list volume_add volume_attach volume_grow
                    volume_delete rebuild].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "rename" ].freeze
  STEPS = %w[renamed rules_updated hostnames_moved done].freeze

  def up
    add_column :change_requests, :renamed_from, :string, limit: 64
    add_column :change_requests, :rename_facts, :jsonb
    add_column :change_requests, :rename_step, :string, limit: 16
    kinds(KINDS_AFTER)
    add_check_constraint :change_requests, "(renamed_from IS NOT NULL) = (kind = 'rename')", name: "change_requests_renamed_from_for_its_kind"
    add_check_constraint :change_requests, "rename_facts IS NULL OR jsonb_typeof(rename_facts) = 'object'", name: "change_requests_rename_facts_is_object"
    add_check_constraint :change_requests, "rename_step IS NULL OR rename_step IN (#{STEPS.map { "'#{_1}'" }.join(', ')})", name: "change_requests_rename_step_known"
  end

  # Refused while any rename is recorded: change records are history, never deleted to roll back.
  def down
    raise ActiveRecord::IrreversibleMigration, "change_requests holds renames: they are history and stay" if select_value("SELECT count(*) FROM change_requests WHERE kind = 'rename'").to_i.positive?

    %w[renamed_from_for_its_kind rename_facts_is_object rename_step_known].each { remove_check_constraint :change_requests, name: "change_requests_#{_1}" }
    kinds(KINDS_BEFORE)
    %i[renamed_from rename_facts rename_step].each { remove_column :change_requests, _1 }
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
