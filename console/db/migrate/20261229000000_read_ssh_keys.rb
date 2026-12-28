# Settings, SSH keys (SSH-KEYS): when an instance's keys (instances.ssh_keys) were last read there, none for those it was made
# with, and why the last try to read them didn't. The job type that reads them (ADR 0003).
class ReadSshKeys < ActiveRecord::Migration[8.1]
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose
                   alias_sync size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install postgres_read
                   postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot maintenance docker_read
                   docker_prune container_logs system_disk old_copy power repository_read ssh_keys].freeze

  def up
    add_column :instances, :ssh_keys_read_at, :datetime
    add_column :instances, :ssh_keys_unread, :string, limit: 300
    jobs([ *JOBS_BEFORE, "ssh_keys_read" ])
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'ssh_keys_read'")
    jobs(JOBS_BEFORE)
    remove_column :instances, :ssh_keys_unread
    remove_column :instances, :ssh_keys_read_at
  end

  private

  def jobs(list)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
