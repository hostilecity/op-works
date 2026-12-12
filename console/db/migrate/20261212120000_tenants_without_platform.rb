# The protected /24 is legacy like the public and private ones (owner, 2026-12-12; ADR 0021 section 4 amended): there's
# no platform tenant, so every tenant has a VLAN and a /28.
class TenantsWithoutPlatform < ActiveRecord::Migration[8.1]
  def up
    execute("DELETE FROM tenants WHERE platform")
    remove_check_constraint :tenants, name: "tenants_vlan_and_28"
    remove_index :tenants, name: "index_tenants_one_platform"
    remove_column :tenants, :platform
    change_column_null :tenants, :vlan_id, false
    add_check_constraint :tenants, "vlan_id BETWEEN 2 AND 4094 AND masklen(subnet) = 28", name: "tenants_vlan_and_28"
  end

  def down
    remove_check_constraint :tenants, name: "tenants_vlan_and_28"
    change_column_null :tenants, :vlan_id, true
    add_column :tenants, :platform, :boolean, null: false, default: false
    add_index :tenants, :platform, unique: true, where: "platform", name: "index_tenants_one_platform"
    add_check_constraint :tenants, "(platform AND vlan_id IS NULL) OR (NOT platform AND vlan_id IS NOT NULL AND vlan_id BETWEEN 2 AND 4094 AND masklen(subnet) = 28)",
                         name: "tenants_vlan_and_28"
  end
end
