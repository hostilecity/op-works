require "rails_helper"

# A change's plan and approval (P2-APPROVE-APPLY, FR-S.2, AC-2.4; mockup run.html).
RSpec.describe "Changes", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:totp_secret) { enrol_second_factor(operator).first }

  before { Integration.transaction { Integration.for("github").change!(settings: { repository: "hostilecity/op-works" }, secret: "github_pat_#{'g' * 40}", actor: operator) } }
  let(:plan_run) { Run.create!(job_type: "propose", parameters: { "project" => "fleet" }, project: "fleet", state: "succeeded", summary: "2 to add, 0 to change, 0 to destroy.", **Run.starter_columns(operator)) }
  let(:change) do
    ChangeRequest.create!(project: "fleet", title: "Add stg-fleet", state: "waiting_for_approval", plan_run:, plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40,
                          pr_number: 7, branch: "console/change-1",
                          files: [ { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "image_ovf" => "/rails/storage/images/d.ova" } } ],
                          **ChangeRequest.requested_by(operator))
  end

  def page = Nokogiri::HTML(response.body)

  def approve(code: totp_code(totp_secret), plan_hash: change.plan_hash) = post approve_change_request_path(change), params: { second_factor_code: code, plan_hash: }

  it "shows the plan, the generated file, the pull request and the approval form with its code box" do
    get change_request_path(change)
    expect(response).to have_http_status(:ok)
    expect(page.text).to include("Waiting for your approval", "2 to add, 0 to change, 0 to destroy.", "tf-config/projects/fleet/instance_stg-fleet.tf", "generated",
                                 "View pull request #7 on GitHub", "of commit bbbbbbb, the pull request's head", "Requested by #{operator.email}")
    expect(page.at_css("input[name=plan_hash]")["value"]).to eq("f" * 64)
    expect(page.at_css("#second_factor_code")).to be_present
    expect(page.at_css("a[href='#{run_path(plan_run)}']").text).to eq("Its full log →")
  end

  it "approves with a fresh second factor only, binding the approval to the plan shown, and starts the apply (AC-2.4)" do
    approve(code: "000000")
    expect(response).to have_http_status(:forbidden)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil)
    expect(Run.where(job_type: "apply")).to be_empty

    approve(plan_hash: "e" * 64) # a plan replaced since the page loaded
    expect(flash[:alert]).to include("no longer the one waiting")
    expect(change.reload.state).to eq("waiting_for_approval")

    approve(code: totp_code(totp_secret, offset: 1))
    expect(change.reload).to have_attributes(state: "applying", approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_base_sha: "a" * 40,
                                             approved_by_label: operator.email)
    apply = change.apply_run
    expect(apply).to have_attributes(job_type: "apply", parameters: { "project" => "fleet", "change_request" => change.id })
    expect(AuditEvent.find_by!(action: "change_request.approved").changeset).to eq("plan_hash" => "f" * 64, "commit" => "b" * 40, "pull_request" => 7)
    get change_request_path(change)
    expect(page.text).to include("Approved: merging and applying", "Approved by #{operator.email}")
    expect(page.at_css("#second_factor_code")).to be_nil
  end

  it "asks for a code even inside the step-up window: an approval is always fresh" do
    get change_request_path(change)
    post approve_change_request_path(change), params: { plan_hash: change.plan_hash }
    expect(response).to have_http_status(:forbidden)
    expect(change.reload.state).to eq("waiting_for_approval")
  end

  it "rejects without merging anything, and only while waiting" do
    post reject_change_request_path(change)
    expect(change.reload).to have_attributes(state: "rejected", ended_by_label: operator.email)
    expect(flash[:notice]).to include("Rejected")
    post reject_change_request_path(change)
    expect(flash[:notice]).to eq("Only a change waiting for approval can be rejected.")
    approve
    expect(change.reload.state).to eq("rejected")
    get change_request_path(change)
    expect(page.text).to include("Rejected by #{operator.email}.")
  end

  it "plans a merged change again after its apply failed, and only then" do
    post plan_again_change_request_path(change)
    expect(flash[:notice]).to eq("Only a merged change whose apply failed can be planned again.")
    change.update!(state: "failed", merge_sha: "c" * 40, failure: "terraform apply exited with status 1")
    get change_request_path(change)
    expect(page.text).to include("merged but not applied", "terraform apply exited with status 1")
    post plan_again_change_request_path(change)
    expect(change.reload.state).to eq("proposing")
    expect(Run.last).to have_attributes(job_type: "propose", parameters: { "project" => "fleet", "change_request" => change.id })
  end

  it "links a run to its change, and says what a proposing change is doing" do
    change.update!(state: "proposing", plan_run: nil)
    get change_request_path(change)
    expect(page.text).to include("Opening the pull request and planning it", "The plan appears here", "Approval opens once the plan is made.")
    run = Runs.start!(job_type: "propose", parameters: { project: "fleet", change_request: change.id }, actor: operator)
    get run_path(run)
    expect(page.at_css("a[href='#{change_request_path(change)}']").text).to eq("Change ##{change.id}")
  end

  it "doesn't refresh itself while waiting for approval, so no newer plan slips under a code being typed (review R88-4)" do
    get change_request_path(change)
    expect(page.css("turbo-cable-stream-source")).to be_empty
    change.update!(state: "applying", approved_plan_hash: change.plan_hash)
    get change_request_path(change)
    expect(page.css("turbo-cable-stream-source").size).to eq(1)
  end

  it "says what a failure leaves: an open pull request and a new request, or Plan again when the merge may have happened (review R88-9)" do
    change.update!(state: "failed", failure: "GitHub wouldn't open the pull request (HTTP 422)")
    get change_request_path(change)
    expect(page.text).to include("Nothing was merged or applied. The pull request stays open on GitHub: close it there. Make a new request to try again.")
    expect(page.css("form[action='#{plan_again_change_request_path(change)}']")).to be_empty
    change.update!(approved_at: Time.current)
    get change_request_path(change)
    expect(page.text).to include("The apply stopped around the merge: Plan again asks GitHub whether it was merged")
    post plan_again_change_request_path(change)
    expect(change.reload.state).to eq("proposing")
  end

  it "refuses to approve once the fleet-cmdb token has expired, and rejecting forgets it (P2-REQUEST)" do
    change.update!(files: [ { "write" => change.files.first["write"].merge("fleet_agent" => true, "image_ovf" => "/rails/storage/images/d.ova") } ])
    change.seal_token!("fleet_prereg_#{'t' * 40}")
    change.update_columns(token_saved_at: 25.hours.ago)
    get change_request_path(change)
    expect(page.text).to include("The fleet-cmdb token expired")
    approve
    expect(change.reload.state).to eq("waiting_for_approval")
    post reject_change_request_path(change)
    expect(change.reload).to have_attributes(state: "rejected", token_box: nil)
  end

  describe "a requested VM's token (P2-REQUEST)" do
    before do
      change.update!(files: [ { "write" => change.files.first["write"].merge("fleet_agent" => true, "image_ovf" => "/rails/storage/images/d.ova") } ])
      change.seal_token!("fleet_prereg_#{'t' * 40}")
    end

    it "closes approval an hour before the token's 24 hours are up (review R89-4)" do
      change.update_columns(token_saved_at: 23.5.hours.ago)
      approve
      expect(change.reload.state).to eq("waiting_for_approval")
    end

    it "takes a new token for a merged change whose token expired, instead of a reject that would leave its file on main (review R89-1)" do
      change.update_columns(merge_sha: "c" * 40, token_saved_at: 25.hours.ago)
      get change_request_path(change)
      expect(page.text).to include("The fleet-cmdb token expired", "can't be rejected")
      expect(page.css("form[action='#{reject_change_request_path(change)}']")).to be_empty
      expect(page.at_css("input#fleet_token")["autocomplete"]).to eq("one-time-code")
      post replace_token_change_request_path(change), params: { fleet_token: "not a token" }
      expect(flash[:alert]).to include("Paste the new one-time token")
      post replace_token_change_request_path(change), params: { fleet_token: "  fleet_prereg_#{'n' * 40} " }
      expect(change.reload).to have_attributes(state: "proposing", token: "fleet_prereg_#{'n' * 40}")
      expect(change.token_saved_at).to be_within(1.minute).of(Time.current)
      expect(Run.last).to have_attributes(job_type: "propose", parameters: { "project" => "fleet", "change_request" => change.id })
      post replace_token_change_request_path(change), params: { fleet_token: "fleet_prereg_#{'n' * 40}" }
      expect(flash[:notice]).to eq("This change doesn't take a new token.")
    end

    it "forgets the token of a change that fails where Plan again can't help, and every token past its lifetime (review R89-5)" do
      change.update_columns(state: "proposing")
      change.failed!(from: "proposing", message: "GitHub wouldn't open the pull request")
      expect(change.reload.token_box).to be_nil
      kept = ChangeRequest.create!(change.attributes.slice("project", "title", "kind", "files", "requested_by_type", "requested_by_id", "requested_by_label").merge("state" => "applying",
                                                                                                                                                        "approved_plan_hash" => "f" * 64, "approved_at" => Time.current, "pr_number" => 8))
      kept.seal_token!("fleet_prereg_#{'k' * 40}")
      kept.failed!(from: "applying", message: "interrupted around the merge")
      expect(kept.reload.token_box).to be_present # Plan again may still use it
      kept.update_columns(token_saved_at: 25.hours.ago)
      RefreshPlansJob.perform_now
      expect(kept.reload).to have_attributes(token_box: nil, token_saved_at: nil)
    end
  end

  it "needs the VM-off confirmation to approve a plan that changes vCPU or memory (FR-2.3)" do
    change.update!(needs_power_off: true, kind: "resize")
    get change_request_path(change)
    expect(page.text).to include("Needs the VM off", "I understand the VM is powered off")
    expect(page.at_css("input#power_off")["required"]).to be_present
    approve
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:alert]).to eq("Nothing was approved: confirm that the VM may be powered off for this change.")
    expect(change.reload.state).to eq("waiting_for_approval")
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false) # the model checks it too
    # The same code still works: the missed box didn't spend it (review R91-6).
    post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash, power_off: "1" }
    expect(change.reload.state).to eq("applying")
  end
end
