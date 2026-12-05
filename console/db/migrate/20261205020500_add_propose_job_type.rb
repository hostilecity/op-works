# The propose job type and the two ways a change's run can end without changing anything (P2-APPROVE-APPLY).
class AddProposeJobType < ActiveRecord::Migration[8.1]
  TYPES = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check].freeze
  REASONS = %w[interrupted not_queued exit_status error locked check_failed].freeze

  def up = listed(TYPES + %w[propose], REASONS + %w[needs_approval refused])

  def down = listed(TYPES, REASONS)

  private

  def listed(types, reasons)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{types.map { connection.quote(_1) }.join(', ')})", name: "runs_job_type_listed"
    remove_check_constraint :runs, name: "runs_failure_reason_known"
    add_check_constraint :runs, "failure_reason IS NULL OR failure_reason IN (#{reasons.map { connection.quote(_1) }.join(', ')})", name: "runs_failure_reason_known"
  end
end
