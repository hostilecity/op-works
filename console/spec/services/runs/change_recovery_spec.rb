require "rails_helper"

# A change whose run stopped never stays proposing or applying (P2-APPROVE-APPLY, review R88-1).
RSpec.describe "Runs.recover_interrupted! and changes" do
  let(:operator) { create(:operator) }
  # One pending change per file: each change here retires its own.
  def change(state, **attributes)
    @changes = (@changes || 0) + 1
    ChangeRequest.create!(root: "legacy/fleet", title: "Old", files: [ { "delete" => "tf-config/projects/fleet/instance_old#{@changes}.tf" } ], kind: "retire", state:,
                          **ChangeRequest.requested_by(operator), **attributes)
  end

  def stopped(job_type, change)
    Run.create!(job_type:, root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "change_request" => change.id }, state: "running",
                heartbeat_at: 1.hour.ago, started_at: 1.hour.ago, **Run.starter_columns(operator))
  end

  it "fails the change of a propose or apply run the worker stopped during, so it can be planned again or requested anew" do
    proposing = change("proposing")
    applying = change("applying", approved_plan_hash: "f" * 64, approved_at: Time.current, pr_number: 7, merge_sha: "c" * 40)
    stopped("propose", proposing)
    stopped("apply", applying)
    plan = Run.create!(job_type: "plan", root: "legacy/fleet", parameters: { "root" => "legacy/fleet" }, state: "running", heartbeat_at: 1.hour.ago, **Run.starter_columns(operator))
    expect(Runs.recover_interrupted!).to eq(3)
    expect(proposing.reload).to have_attributes(state: "failed", failure: include("Interrupted: the worker stopped"))
    expect(applying.reload).to have_attributes(state: "failed", plan_again?: true)
    expect(plan.reload.state).to eq("failed")
  end

  it "leaves a change that already moved on alone" do
    waiting = change("waiting_for_approval")
    stopped("propose", waiting)
    Runs.recover_interrupted!
    expect(waiting.reload.state).to eq("waiting_for_approval")
  end
end
