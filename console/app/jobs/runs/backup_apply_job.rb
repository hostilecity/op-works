module Runs
  # Applies an instance's backup policy (FR-5.x, ADR 0007).
  class BackupApplyJob < RunJob
    job_type "backup_apply", arrives_in: "P5-POLICIES"
    parameter :instance, :name
  end
end
