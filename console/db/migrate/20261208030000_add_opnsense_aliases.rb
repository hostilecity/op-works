# OPNsense's aliases as the worker last read them (ACCESS-EGRESS, FR-6.5): the owner makes them in OPNsense, and an
# instance may be allowed egress to one. The console never creates, edits or deletes one; it reads them, read-only,
# with the OPNsense integration (alias_sync runs), so the web app never calls OPNsense.
class AddOpnsenseAliases < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "alias_sync" ].freeze

  def up
    create_table :opnsense_aliases do |t|
      t.string :name, limit: 32, null: false
      t.string :alias_type, limit: 32, null: false
      t.string :description, limit: 255
      t.integer :entries
      t.datetime :seen_at, null: false
      # Set when a sync no longer finds it; cleared when it is back. A grant to a missing alias is flagged.
      t.datetime :missing_since
      t.timestamps
      t.index :name, unique: true
    end
    replace(JOBS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'alias_sync'")
    replace(JOBS_BEFORE)
    drop_table :opnsense_aliases
  end

  private

  def replace(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
