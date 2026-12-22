# When an apply of a change first did something (CHANGE-PAGE; review of #371): a play, a disconnect, a power-off or
# Terraform's apply. touch_recorded: false for the changes from before it, whose page can't say nothing was touched.
class AddTouchedAtToChangeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :touched_at, :datetime
    add_column :change_requests, :touch_recorded, :boolean, null: false, default: false
    change_column_default :change_requests, :touch_recorded, from: false, to: true
  end
end
