# Grow and Delete a volume (VOLUME-DISKS part 3, ADR 0017): two change kinds, volume_grow and volume_delete, and the
# volume each acts on, by its disk file (change_requests.volume_path), which the plan check and the worker's sequence
# read. No other change has one. volume_powered_off_at: when the worker powered the volume's instance off for a Grow,
# cleared once it powered it on again; while set, the next propose or apply run of the change powers it on first.
class AddVolumeGrowAndDelete < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list volume_add volume_attach].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "volume_grow", "volume_delete" ].freeze

  def up
    add_column :change_requests, :volume_path, :string, limit: 255
    add_column :change_requests, :volume_powered_off_at, :datetime
    kinds(KINDS_AFTER)
    add_check_constraint :change_requests, "(volume_path IS NOT NULL) = (kind IN ('volume_grow', 'volume_delete'))", name: "change_requests_volume_path_for_its_kinds"
  end

  # Refused while any Grow or Delete is recorded: change records are history, never deleted to roll back.
  def down
    if select_value("SELECT count(*) FROM change_requests WHERE kind IN ('volume_grow', 'volume_delete')").to_i.positive?
      raise ActiveRecord::IrreversibleMigration, "change_requests holds volume Grow or Delete changes: they are history and stay"
    end

    remove_check_constraint :change_requests, name: "change_requests_volume_path_for_its_kinds"
    kinds(KINDS_BEFORE)
    remove_column :change_requests, :volume_powered_off_at
    remove_column :change_requests, :volume_path
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
