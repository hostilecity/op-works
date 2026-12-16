# The network project's tenant settings as its last plan read them (ACCESS-V3): tenant_management (where SSH into every
# tenant comes from) and tenant_baseline (what every tenant reaches besides DNS, time and the web), from
# tf-config/projects/network/networks.auto.tfvars on main. The web app has no checkout, so the Access tabs' built-in rows
# read them here. One row, replaced at each plan of the network project.
class CreateNetworkSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :network_settings do |t|
      t.jsonb :management, null: false, default: {}
      t.jsonb :baseline, null: false, default: {}
      t.datetime :read_at, null: false
      t.bigint :run_id
      t.timestamps
      t.check_constraint "jsonb_typeof(management) = 'object' AND jsonb_typeof(baseline) = 'object'", name: "network_settings_maps"
    end
  end
end
