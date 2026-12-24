# Detach a volume from its instance (VOLUME-DELETE-ATTACHED, FR-7.1, ADR 0017): one more change kind, volume_detach, of one
# volume (volume_path), with the act it is on (detach_step) and what it knows of the disk (detach_facts, DetachChange).
class AddVolumeDetach < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list volume_add volume_attach volume_grow
                    volume_delete rebuild rename].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "volume_detach" ].freeze
  STEPS = %w[unmounting unmounted merging detaching detached].freeze

  def up
    add_column :change_requests, :detach_step, :string, limit: 16
    add_column :change_requests, :detach_facts, :jsonb
    kinds(KINDS_AFTER, %w[volume_grow volume_delete volume_detach])
    add_check_constraint :change_requests, "detach_facts IS NULL OR jsonb_typeof(detach_facts) = 'object'", name: "change_requests_detach_facts_is_object"
    add_check_constraint :change_requests, "detach_step IS NULL OR detach_step IN (#{list(STEPS)})", name: "change_requests_detach_step_known"
  end

  # Refused while any detach is recorded: change records are history, never deleted to roll back.
  def down
    raise ActiveRecord::IrreversibleMigration, "change_requests holds detaches: they are history and stay" if select_value("SELECT count(*) FROM change_requests WHERE kind = 'volume_detach'").to_i.positive?

    %w[detach_facts_is_object detach_step_known].each { remove_check_constraint :change_requests, name: "change_requests_#{_1}" }
    kinds(KINDS_BEFORE, %w[volume_grow volume_delete])
    %i[detach_step detach_facts].each { remove_column :change_requests, _1 }
  end

  private

  def kinds(all, with_volume)
    %w[kind volume_path_for_its_kinds].each { remove_check_constraint :change_requests, name: "change_requests_#{_1}" }
    add_check_constraint :change_requests, "kind IN (#{list(all)})", name: "change_requests_kind"
    add_check_constraint :change_requests, "(volume_path IS NOT NULL) = (kind IN (#{list(with_volume)}))", name: "change_requests_volume_path_for_its_kinds"
  end

  def list(values) = values.map { "'#{_1}'" }.join(", ")
end
