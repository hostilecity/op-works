# What a change does, in plain facts, as the worker made it from the plan that waits for approval (CHANGE-PAGE,
# Runs::ChangeSummary), stored in the update that sets plan_hash. Null for a change from before: its page shows the
# plan's counts.
class AddPlanSummaryToChangeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :plan_summary, :jsonb
    add_check_constraint :change_requests, "plan_summary IS NULL OR jsonb_typeof(plan_summary) = 'object'::text", name: "change_requests_plan_summary_is_object"
  end
end
