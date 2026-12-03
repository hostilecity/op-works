module Runs
  # terraform plan for one project's root (FR-1.3, FR-2.x). Read-only: plans never change anything.
  class PlanJob < RunJob
    job_type "plan", arrives_in: "P1-DRIFT"
    parameter :project, :project
  end
end
