module Runs
  # Restores an instance's latest backup somewhere safe and checks it (FR-5.x, ADR 0007).
  class RestoreTestJob < RunJob
    job_type "restore_test", arrives_in: "P5-RUNS"
    parameter :instance, :name
  end
end
