# Tenants (ACCESS-SEGMENTS, ADR 0021): a project's own VLAN and /28 behind OPNsense, with a posture. Projects stay
# config/console.yml entries and Terraform roots; a project with no row is legacy. The platform tenant is a row for
# protected's existing /24, with no VLAN. VLAN IDs and subnets are unique, so two tenants can never share one.
class AddTenants < ActiveRecord::Migration[8.1]
  def change
    create_table :tenants do |t|
      t.string :project, limit: 63, null: false, index: { unique: true }
      t.string :posture, limit: 16, null: false
      t.integer :vlan_id, index: { unique: true }
      t.cidr :subnet, null: false, index: { unique: true }
      t.boolean :platform, null: false, default: false
      t.string :state, limit: 24, null: false
      t.string :vlan_device, limit: 16
      t.string :interface_identifier, limit: 16
      t.references :change_request, foreign_key: { on_delete: :nullify }
      t.timestamps
      t.check_constraint "posture IN ('public', 'protected', 'private')", name: "tenants_posture_known"
      t.check_constraint "state IN ('creating', 'awaiting_assignment', 'ready', 'deleting')", name: "tenants_state_known"
      t.check_constraint "(platform AND vlan_id IS NULL) OR (NOT platform AND vlan_id IS NOT NULL AND vlan_id BETWEEN 2 AND 4094 AND masklen(subnet) = 28)",
                         name: "tenants_vlan_and_28"
      t.index :platform, unique: true, where: "platform", name: "index_tenants_one_platform"
    end
  end
end
