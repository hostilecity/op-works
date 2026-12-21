# Console-assigned static MAC addresses (VOLUME-REBUILD; owner, 2026-12-21): each one ever given out, to a new
# instance at its request or an existing one at its first rebuild, in ESXi's static range 00:50:56:00:00:00 to
# 00:50:56:3f:ff:ff (number: the last 22 bits). Rows are never deleted, so no address is given out twice, whatever
# root or tenant, current or retired.
class CreateMacAddresses < ActiveRecord::Migration[8.1]
  def change
    create_table :mac_addresses do |t|
      t.integer :number, null: false
      t.string :address, limit: 17, null: false
      t.string :tenant, limit: 64, null: false
      t.string :instance_name, limit: 64, null: false
      t.timestamps
      t.index :number, unique: true
      t.index :address, unique: true
      t.check_constraint "number BETWEEN 0 AND 4194303", name: "mac_addresses_number_in_range"
      t.check_constraint "address ~ '^00:50:56:[0-3][0-9a-f]:[0-9a-f]{2}:[0-9a-f]{2}$'", name: "mac_addresses_address_static"
    end
  end
end
