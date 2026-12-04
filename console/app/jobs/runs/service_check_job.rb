module Runs
  # Ansible in check mode for one role on one instance (FR-4.x, ADR 0009).
  class ServiceCheckJob < RunJob
    job_type "service_check", arrives_in: "P4-ROLES"
    parameter :instance, :name
    parameter :role, :name
  end
end
