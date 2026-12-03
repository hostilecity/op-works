module Runs
  # terraform apply of an approved plan, from a merged commit on main (FR-S.2, ADR 0001). One apply at a time per
  # project's Terraform root: Solid Queue's concurrency limit queues the others, and Runs::TerraformLock is the guard
  # inside the worker; Terraform's own state lock is the last backstop (FR-S.1).
  class ApplyJob < RunJob
    job_type "apply", arrives_in: "P2-APPROVE-APPLY"
    parameter :project, :project
    parameter :plan_run, :run, type: "plan", state: %w[succeeded]

    # The plan must be for the same project, so the apply holds the right root (review R71-9).
    validate_parameters do |values|
      { "plan_run" => "is a plan for another project" } unless Run.find(values["plan_run"]).project == values["project"]
    end

    # Longer than any apply can run (its commands' timeouts together), so the limit never lapses mid-apply.
    limits_concurrency to: 1, key: ->(run_id) { "apply:#{Run.find(run_id).project}" }, duration: 8.hours
  end
end
