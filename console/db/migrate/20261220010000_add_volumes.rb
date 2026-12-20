# Volumes on the Disks screen (VOLUME-DISKS part 2, ADR 0017): each volume's own disk file as its root's last plan found
# it, one row per vsphere_virtual_disk, kept with removed_at once it is gone so its history stays. Two change kinds,
# volume_add and volume_attach, and one job type, volumes: the Ansible step that formats a blank volume and mounts it
# after the apply (ADR 0003's amendment, proposed for the owner's approval).
class AddVolumes < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "volume_add", "volume_attach" ].freeze
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
                   size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install
                   postgres_read postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "volumes" ].freeze

  def up
    create_table :volumes do |t|
      t.string :tenant, limit: 63, null: false
      # Its vsphere_virtual_disk's address in the root, and its file on the datastore.
      t.string :address, limit: 255, null: false
      t.string :path, limit: 255, null: false
      t.string :name, limit: 63, null: false
      # Its size as git declares it, as Terraform's state records it, and as vSphere reports it through the VM it is
      # attached to (nil when attached to none): state's is never trusted alone (VOLUMES-SPIKE quirk 1).
      t.integer :declared_gb
      t.integer :recorded_gb
      t.integer :real_gb
      # The instance whose file declares it (nil: unattached, in a volumes_<instance>.tf), the instance state has it
      # attached to and at which unit, and the volumes file that declares it.
      t.string :instance_name, limit: 63
      t.string :attached_to, limit: 63
      t.integer :unit_number
      t.string :volumes_file, limit: 63
      t.references :last_plan_run, foreign_key: { to_table: :runs, on_delete: :nullify }
      t.datetime :observed_at, null: false
      t.datetime :removed_at
      t.timestamps
      t.index %i[tenant address], unique: true
    end
    kinds(KINDS_AFTER)
    jobs(JOBS_AFTER)
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'volumes'")
    execute("DELETE FROM change_requests WHERE kind IN ('volume_add', 'volume_attach')")
    jobs(JOBS_BEFORE)
    kinds(KINDS_BEFORE)
    drop_table :volumes
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end

  def jobs(jobs)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{jobs.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
