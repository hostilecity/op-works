# Each network of a tenant is a rail (TENANT-RAILS, ADR 0026). A new tenant has the one rail that its own columns describe,
# copied here; those columns stay, and are what counts until a later release (TenantRail).
class CreateTenantRails < ActiveRecord::Migration[8.1]
  def up
    create_table :tenant_rails do |t|
      t.references :tenant, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :key, limit: 63, null: false, index: { unique: true }
      t.string :posture, limit: 16, null: false
      t.integer :vlan_id, null: false, index: { unique: true }
      t.cidr :subnet, null: false, index: { unique: true }
      t.string :state, limit: 24, null: false
      t.string :vlan_device, limit: 16
      t.string :interface_identifier, limit: 16
      t.timestamps
      t.index %i[tenant_id posture], unique: true
      t.check_constraint "key ~ '^[a-z][a-z0-9-]{0,23}(/(public|protected|private))?$'", name: "tenant_rails_key_shape"
      t.check_constraint "posture IN ('public', 'protected', 'private')", name: "tenant_rails_posture_known"
      t.check_constraint "position('/' in key) = 0 OR split_part(key, '/', 2) = posture", name: "tenant_rails_key_says_posture"
      t.check_constraint "state IN ('creating', 'awaiting_assignment', 'ready', 'deleting')", name: "tenant_rails_state_known"
      t.check_constraint "vlan_id BETWEEN 2 AND 4094 AND masklen(subnet) = 28", name: "tenant_rails_vlan_and_28"
    end
    execute <<~SQL
      INSERT INTO tenant_rails (tenant_id, key, posture, vlan_id, subnet, state, vlan_device, interface_identifier, created_at, updated_at)
      SELECT id, key, posture, vlan_id, subnet, state, vlan_device, interface_identifier, created_at, updated_at FROM tenants WHERE NOT legacy
    SQL
  end

  def down = drop_table(:tenant_rails)
end
