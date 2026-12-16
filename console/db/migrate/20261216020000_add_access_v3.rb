# ACCESS-V3. The network project's tenant settings as the last plan of main read them: tenant_management (where SSH into every
# tenant comes from) and tenant_baseline (what every tenant reaches besides DNS, time and the web), from
# tf-config/projects/network/networks.auto.tfvars on main. The web app has no checkout, so the Access tabs' built-in rows
# read them here. One row, replaced at each plan of main's network project.
#
# And a change's joined_from: an access change that took another operation while it waited for approval holds what it
# was before (files, title, plan, head), until its propose run pushes the new file or puts it back as it was.
class AddAccessV3 < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :joined_from, :jsonb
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
