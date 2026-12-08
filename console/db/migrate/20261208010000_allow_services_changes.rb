# A change of an instance's services (P4-INSTALL, ADR 0009): writes its instance_<name>.services.yml through a pull
# request, checked by Ansible before approval (the service_propose job type) and applied by Ansible after the merge.
class AllowServicesChanges < ActiveRecord::Migration[8.1]
  KINDS_BEFORE = %w[request resize retire agent_version].freeze
  KINDS_AFTER = [ *KINDS_BEFORE, "services" ].freeze
  JOBS_BEFORE = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire].freeze
  JOBS_AFTER = [ *JOBS_BEFORE, "service_propose" ].freeze

  def up
    replace(:change_requests, "kind", "change_requests_kind", KINDS_AFTER)
    replace(:runs, "job_type", "runs_job_type_listed", JOBS_AFTER)
  end

  def down
    execute("DELETE FROM change_requests WHERE kind = 'services'")
    execute("DELETE FROM runs WHERE job_type = 'service_propose'")
    replace(:change_requests, "kind", "change_requests_kind", KINDS_BEFORE)
    replace(:runs, "job_type", "runs_job_type_listed", JOBS_BEFORE)
  end

  private

  def replace(table, column, name, values)
    remove_check_constraint table, name: name
    add_check_constraint table, "#{column} IN (#{values.map { "'#{_1}'" }.join(', ')})", name: name
  end
end
