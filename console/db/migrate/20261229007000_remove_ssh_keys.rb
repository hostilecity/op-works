# Removing a key that is on every instance (SSH-KEYS). removing: the change that takes it off main, and who gave the code for that, while
# it goes. off_since: a removal that didn't go through left it off some instances. removed_ssh_keys: those that main says were taken off, which an instance that comes back late still loses.
class RemoveSshKeys < ActiveRecord::Migration[8.1]
  def change
    add_column :ssh_keys, :removing, :jsonb
    add_column :ssh_keys, :off_since, :datetime
    create_table :removed_ssh_keys do |t|
      t.string :fingerprint, limit: 64, null: false, index: { unique: true }
      t.string :name, limit: 255, null: false
      t.date :removed_on, null: false
      t.timestamps
    end
  end
end
