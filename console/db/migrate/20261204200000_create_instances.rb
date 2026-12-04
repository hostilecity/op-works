# Instances (P1-IMPORT, FR-1.2): every VM in a project's Terraform root, as the latest plan saw it in git, in state and
# in vSphere. Rows are written by the worker's plan runs; protected is set by hand (bin/rails instances:protect).
class CreateInstances < ActiveRecord::Migration[8.1]
  def change
    create_table :instances do |t|
      t.string :project, null: false, limit: 64
      t.string :name, null: false, limit: 64
      t.string :address, null: false, limit: 255 # module.<name> in the project's root
      t.boolean :in_git, null: false, default: false
      t.boolean :in_state, null: false, default: false
      t.string :planned_action, limit: 32 # what the latest plan would do to it: no-op, update, create, delete, replace
      t.string :power_state, limit: 32
      t.integer :num_cpus
      t.integer :memory_mb
      t.integer :disk_gb
      t.string :ipv4, limit: 64
      t.string :dns_name, limit: 255
      t.string :guest_id, limit: 64 # as declared to vSphere
      t.string :os, limit: 64 # what the VM actually runs (OQ-5)
      t.boolean :protected, null: false, default: false
      t.datetime :observed_at
      t.references :last_plan_run, foreign_key: { to_table: :runs, on_delete: :nullify }
      t.datetime :removed_at # gone from git and state
      t.timestamps
    end
    add_index :instances, %i[project name], unique: true
    add_check_constraint :instances, "planned_action IS NULL OR planned_action IN ('no-op', 'update', 'create', 'delete', 'replace')",
                         name: "instances_planned_action_known"
  end
end
