# MOUNT-MOVE (FR-7.3): the old copies of a service's data on each instance's disks, as the daily size check found them (FoundCopy).
class AddOldCopies < ActiveRecord::Migration[8.1]
  def change
    add_column :instances, :old_copies, :jsonb, default: [], null: false
    add_check_constraint :instances, "jsonb_typeof(old_copies) = 'array'", name: "instances_old_copies_is_array"
  end
end
