require "rails_helper"
require Rails.root.join("db/migrate/20261227230000_add_dismissal_to_change_requests.rb").to_s

# The failed changes of before UX-UNDER-WAY, marked as read once: only those that are over, with nothing known to be half
# done. Against the real PostgreSQL; the example's transaction undoes it all.
RSpec.describe AddDismissalToChangeRequests do
  let(:migration) { described_class.new }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
    ChangeRequest.reset_column_information
  end

  def failed!(kind = "resize", at: 2.days.ago, **attributes)
    change = ChangeRequest.new(root: "shop", kind:, title: "x", state: "failed", files: [ {} ], target_path: "tf-config/tenants/shop/instance_web-1.tf", requested_by_type: "system", requested_by_label: "system", **attributes)
    change.save!(validate: false)
    change.update_columns(updated_at: at)
    change
  end

  it "marks those that failed a day ago and are over, and none that can be tried again or is half done" do
    over = failed!
    left = [ failed!(at: 1.hour.ago), failed!(touched_at: 2.days.ago), failed!(volume_powered_off_at: 2.days.ago), failed!(merge_sha: "a" * 40, merged_at: 2.days.ago), failed!(pr_number: 1, approved_at: 2.days.ago),
             failed!(pr_number: 2, replan_head_sha: "b" * 40), failed!("access", joined_from: { "operations" => [] }), failed!("access_list", apply_run_id: Run.create!(job_type: "apply", state: "failed", failure_reason: "error", parameters: {}, **Run.starter_columns(Audit::SYSTEM)).id) ]
    migration.migrate(:down)
    migration.migrate(:up)
    ChangeRequest.reset_column_information
    expect(ChangeRequest.where.not(dismissed_at: nil).ids).to eq([ over.id ])
    expect(ChangeRequest.where(dismissed_at: nil).ids).to match_array(left.map(&:id))
    expect(left.drop(3).map { ChangeRequest.find(_1.id).plan_again? }).to all(be(true))
  end
end
