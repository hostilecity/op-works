# A deploy key that is being removed (SSH-KEYS): since when and who asked, with a code. No instance is made with it from then on. It
# comes off the instances first, then out of git, and the row goes once main hasn't got it.
class RemoveDeployKeys < ActiveRecord::Migration[8.1]
  def change
    add_column :ssh_keys, :removing_at, :datetime
    add_reference :ssh_keys, :removed_by, foreign_key: { to_table: :operators, on_delete: :nullify }, index: false
  end
end
