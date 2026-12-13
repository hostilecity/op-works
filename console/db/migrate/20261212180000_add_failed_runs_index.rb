# The top bar's bell (TOPBAR-BELL) reads failed runs on every page, by job type, newest first, and looks for a later run
# of each: a partial index on the failed ones keeps that read small as the run history grows.
class AddFailedRunsIndex < ActiveRecord::Migration[8.1]
  def change
    add_index :runs, %i[job_type id], where: "state = 'failed'", name: "index_runs_failed_by_job_type"
  end
end
