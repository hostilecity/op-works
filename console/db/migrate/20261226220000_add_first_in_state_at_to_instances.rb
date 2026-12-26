# When an instance was first seen to exist (FIRST-RUN, FR-1.4): kept for good, whatever a later plan reads, so a console
# that has had an instance never shows a new console's steps again. Every instance recorded until now counts.
class AddFirstInStateAtToInstances < ActiveRecord::Migration[8.1]
  def up
    add_column :instances, :first_in_state_at, :datetime
    execute "UPDATE instances SET first_in_state_at = created_at"
  end

  def down = remove_column(:instances, :first_in_state_at)
end
