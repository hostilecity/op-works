# Keys to take off an instance (SSH-KEYS), each kept until the instance was seen without it: who asked, and why the last try
# didn't. The job type that takes them off (ADR 0003).
class TakeSshKeysOff < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose
                   alias_sync size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install postgres_read
                   postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot maintenance docker_read
                   docker_prune container_logs system_disk old_copy power repository_read ssh_keys ssh_keys_read].freeze

  def up
    create_table :ssh_key_removals do |t|
      t.references :instance, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :fingerprint, limit: 64, null: false
      t.string :key_name, limit: 255, null: false
      t.string :asked_by_label, limit: 254, null: false
      t.string :note, limit: 300
      t.datetime :done_at
      t.timestamps
      t.index %i[instance_id fingerprint], unique: true, where: "done_at IS NULL", name: "index_ssh_key_removals_pending"
    end
    jobs([ *JOBS_BEFORE, "ssh_keys_remove" ])
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'ssh_keys_remove'")
    jobs(JOBS_BEFORE)
    drop_table :ssh_key_removals
  end

  private

  def jobs(list)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
