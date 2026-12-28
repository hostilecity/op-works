# SSH-KEYS, step 2: a deploy key goes on the instances that exist too. everywhere_at: since when that is approved for the key.
# ssh_keys_note: why the last try didn't put it on this instance. A kind of change that only adds a tenant's deploy key, and the job type
# that puts it on them (ADR 0003).
class PutDeployKeysOnInstances < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list volume_add volume_attach volume_grow
                    volume_delete rebuild rename volume_detach put_back].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "deploy_key" ].freeze
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose
                   alias_sync size_check backup_check restore tenant_assign tenant_unassign pull_close abandon pull_reconcile service_install postgres_read
                   postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot maintenance docker_read
                   docker_prune container_logs system_disk old_copy power repository_read].freeze

  def up
    add_column :ssh_keys, :everywhere_at, :datetime
    add_column :instances, :ssh_keys_note, :string, limit: 300
    kinds(KINDS_AFTER)
    jobs([ *JOBS_BEFORE, "ssh_keys" ])
  end

  # Refused while one is recorded: change records are history, never deleted to roll back.
  def down
    raise ActiveRecord::IrreversibleMigration, "change_requests holds deploy_key changes: they are history and stay" if select_value("SELECT count(*) FROM change_requests WHERE kind = 'deploy_key'").to_i.positive?

    kinds(KINDS_BEFORE)
    execute("DELETE FROM runs WHERE job_type = 'ssh_keys'")
    jobs(JOBS_BEFORE)
    remove_column :instances, :ssh_keys_note
    remove_column :ssh_keys, :everywhere_at
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end

  def jobs(list)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end
end
