module Runs
  # Ansible applying one role to one instance after approval (FR-4.x, ADR 0009). The role's own typed inputs are checked
  # against its catalog entry when P4-INSTALL adds them.
  class ServiceApplyJob < RunJob
    job_type "service_apply", arrives_in: "P4-INSTALL"
    parameter :instance, :name
    parameter :role, :name
  end
end
