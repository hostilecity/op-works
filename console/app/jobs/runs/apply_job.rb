module Runs
  # terraform apply of an approved plan, from a merged commit on main (FR-S.2, ADR 0001). One apply at a time per
  # project's Terraform root: Solid Queue's concurrency limit queues the others, and Runs::TerraformLock is the guard
  # inside the worker; Terraform's own state lock is the last backstop (FR-S.1).
  class ApplyJob < RunJob
    job_type "apply", arrives_in: "P2-APPROVE-APPLY"
    parameter :project, :project
    parameter :plan_run, :run, type: "plan", state: %w[succeeded]

    limits_concurrency to: 1, key: ->(run_id) { "apply:#{Run.find(run_id).project}" }, duration: 3.hours
  end
end
