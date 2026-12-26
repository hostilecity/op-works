# FR-S.2 (owner, 2026-12-26): with the plan that waits for approval, all of it that an apply acts on, which must be the same
# for the approval to stand once main has moved (Runs::MainMoved). None for a plan from before this: it asks again.
class AddPlanExactHash < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :plan_exact_hash, :string, limit: 64
  end
end
