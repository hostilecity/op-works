# An apply waiting for CI before its merge (review of #253) gives its worker thread back between two looks: its run stays
# running, parked until its job, enqueued again, comes back (RunJob, Run#park!). parked_until is when that is due;
# ci_wait what the wait has seen so far (Runs::ApplyJob#await_checks!), kept across the job's executions. A parked apply
# stopped by rejecting its change ends cancelled, for the reason "rejected".
class AddRunParking < ActiveRecord::Migration[8.1]
  REASONS = %w[interrupted not_queued exit_status error locked check_failed needs_approval refused].freeze

  def up
    add_column :runs, :parked_until, :datetime
    add_column :runs, :ci_wait, :jsonb
    reasons(REASONS + %w[rejected])
  end

  def down
    execute("UPDATE runs SET failure_reason = 'refused' WHERE failure_reason = 'rejected'") # stopped before the merge: refused
    reasons(REASONS)
    remove_column :runs, :ci_wait
    remove_column :runs, :parked_until
  end

  private

  def reasons(list)
    remove_check_constraint :runs, name: "runs_failure_reason_known"
    add_check_constraint :runs, "failure_reason IS NULL OR failure_reason IN (#{list.map { connection.quote(_1) }.join(', ')})", name: "runs_failure_reason_known"
  end
end
