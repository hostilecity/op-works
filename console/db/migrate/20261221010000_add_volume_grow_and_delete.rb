# Grow and Delete a volume (VOLUME-DISKS part 3, ADR 0017): two change kinds, volume_grow and volume_delete, and the
# volume each acts on, by its disk file (change_requests.volume_path), which the plan check and the worker's sequence
# read. No other change has one.
class AddVolumeGrowAndDelete < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list volume_add volume_attach].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "volume_grow", "volume_delete" ].freeze

  def up
    add_column :change_requests, :volume_path, :string, limit: 255
    kinds(KINDS_AFTER)
    add_check_constraint :change_requests, "(volume_path IS NOT NULL) = (kind IN ('volume_grow', 'volume_delete'))", name: "change_requests_volume_path_for_its_kinds"
  end

  def down
    execute("DELETE FROM change_requests WHERE kind IN ('volume_grow', 'volume_delete')")
    remove_check_constraint :change_requests, name: "change_requests_volume_path_for_its_kinds"
    kinds(KINDS_BEFORE)
    remove_column :change_requests, :volume_path
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
