# Phase 4's services (P4-INSTALL, FR-4.2, ADR 0009). The web app has no checkout of the repository, so the worker records
# what main says: the catalog (service_catalogs) and each instance's services file (instance_services), at each plan of
# its project. A check run (Ansible --check --diff) records what it found (service_checks). Secret inputs are sealed to
# the worker (service_secrets), never in git (AC-4.3). The VM access integration holds the worker's SSH key.
class AddServicesState < ActiveRecord::Migration[8.1]
  BEFORE = %w[vsphere github cloudflare state_bucket fleet_cmdb opnsense].freeze
  AFTER = [ *BEFORE, "vm_access" ].freeze

  def up
    replace(AFTER)

    create_table :service_catalogs do |t|
      t.string :commit_sha, limit: 40, null: false
      t.jsonb :entries, null: false, default: {}
      t.datetime :synced_at, null: false
      t.timestamps
    end

    create_table :instance_services do |t|
      t.string :project, limit: 63, null: false
      t.string :name, limit: 63, null: false
      # generated: the console's file, intact; edited: a services file not the console's, or edited since; none: no file.
      t.string :state, limit: 16, null: false
      t.jsonb :services, null: false, default: {}
      t.string :problem, limit: 500
      t.string :commit_sha, limit: 40, null: false
      t.datetime :synced_at, null: false
      t.timestamps
      t.index %i[project name], unique: true
    end
    add_check_constraint :instance_services, "state IN ('generated', 'edited', 'none')", name: "instance_services_state_known"

    create_table :service_checks do |t|
      t.string :project, limit: 63, null: false
      t.string :name, limit: 63, null: false
      t.references :run, null: false, foreign_key: true
      # in_sync: nothing would change. drifted: Ansible would change something. failed: the check didn't finish.
      t.string :state, limit: 16, null: false
      t.integer :changed_tasks
      t.string :commit_sha, limit: 40
      t.datetime :checked_at, null: false
      t.timestamps
      t.index %i[project name checked_at]
    end
    add_check_constraint :service_checks, "state IN ('in_sync', 'drifted', 'failed')", name: "service_checks_state_known"

    create_table :service_secrets do |t|
      t.string :name, limit: 63, null: false
      t.binary :box, null: false
      t.string :set_by_label, limit: 254, null: false
      t.datetime :set_at, null: false
      t.timestamps
      t.index :name, unique: true
    end
    add_check_constraint :service_secrets, "name ~ '^[A-Z][A-Z0-9_]{0,62}$'", name: "service_secrets_name_shape"
  end

  def down
    drop_table :service_secrets
    drop_table :service_checks
    drop_table :instance_services
    drop_table :service_catalogs
    execute("DELETE FROM integrations WHERE provider = 'vm_access'")
    replace(BEFORE)
  end

  private

  def replace(providers)
    remove_check_constraint :integrations, name: "integrations_provider_known"
    add_check_constraint :integrations, "provider IN (#{providers.map { "'#{_1}'" }.join(', ')})", name: "integrations_provider_known"
  end
end
