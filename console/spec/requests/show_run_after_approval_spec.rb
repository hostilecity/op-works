require "rails_helper"

# Approving a change, and every other way on from its page that starts a run, lands on that run's page (owner,
# 2026-12-14): its log follows the run live, and when the run fails it is read in place, beside why, with a link back to
# the change named for what it waits for next. An apply refused because Infra CI failed says so, there and on the
# change's page, which waits for approval again; one approved while CI runs says it's waiting for it.
RSpec.describe "The run after approving a change", :signed_in, type: :request do
  include_context "terraform stand-ins" # the integrations an apply opens, set up
  let(:operator) { Operator.find_by!(email: "operator@example.com") } # the one signed in, not the stand-ins' own
  let!(:totp_secret) { enrol_second_factor(operator).first }
  let(:plan_run) do
    Run.create!(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "succeeded",
                summary: "1 to add, 0 to change, 0 to destroy.", started_at: 3.minutes.ago, finished_at: 2.minutes.ago, **Run.starter_columns(operator))
  end
  let(:change) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Add stg-fleet", state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40,
                          pr_number: 7, branch: "console/change-1",
                          files: [ { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } ],
                          **ChangeRequest.requested_by(operator))
  end

  before { change.update!(plan_run:) }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("#run_change")

  def dump(name)
    return unless ENV["RUN_DUMPS"]

    FileUtils.mkdir_p(ENV["RUN_DUMPS"])
    File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)
  end

  # Infra CI's runs on the change's pull request, as GitHub lists them.
  def check_runs(runs)
    runs = runs.map { { head_sha: "b" * 40, event: "pull_request", head_branch: "console/change-1", head_repository: { full_name: "hostilecity/op-works" } }.merge(_1) }
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/actions/workflows/infra-ci.yml/runs?head_sha=#{'b' * 40}&branch=console%2Fchange-1&event=pull_request&per_page=100")
      .to_return(status: 200, body: { total_count: runs.size, workflow_runs: runs }.to_json)
  end

  it "lands on the apply run, which stays put when Infra CI failed: its log and why, and the way back to approve again" do
    post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash }
    apply = change.reload.apply_run
    expect(response).to redirect_to(run_path(apply))
    expect(flash[:notice]).to eq("Approved. The worker merges the pull request and applies the merged commit.")

    follow_redirect!
    expect(page.at_css("#run_#{apply.id}_header [aria-label=State]").text.squish).to eq("Queued")
    expect(card.text.squish).to include("Approved: merging and applying", "Change ##{change.id}: Add stg-fleet", "Back to change ##{change.id} →")
    expect(page.css("turbo-cable-stream-source").size).to eq(2) # the header with its change, and the log, live
    expect(page.at_css("[aria-live=polite] #run_change")).to be_present

    check_runs([ { status: "completed", conclusion: "failure" } ])
    Runs::ApplyJob.perform_now(apply.id)
    get run_path(apply)
    dump("run-failed-apply")
    expect(page.at_css("#run_#{apply.id}_header [aria-label=State]").text.squish).to include("Failed: refused", "The change was refused before anything changed.")
    why = "Infra CI failed on pull request #7 (Infra CI): nothing was merged. Its log on GitHub says why. " \
          "The change waits for your approval again: re-run it in GitHub if it was a flake and approve again once it passes, or reject the change"
    expect(page.css("#run_#{apply.id}_log li").map(&:text).last).to eq("Failed: #{why}")
    expect(card.text.squish).to include("Waiting for your approval", why)
    expect(card.at_css("a[href='#{change_request_path(change)}']").text).to eq("Review and approve change ##{change.id} →")

    get change_request_path(change) # the change says why it waits again, and takes the same plan's approval
    expect(page.at_css("section[aria-label=State]").text.squish).to include("Waiting for your approval", why)
    expect(page.at_css("#second_factor_code")).to be_present

    get run_path(plan_run) # an older run of the change doesn't speak for the newer one
    expect(card.text.squish).to include("Waiting for your approval", "Review and approve change ##{change.id} →")
    expect(card.text).not_to include(why)

    post reject_change_request_path(change)
    expect(change.reload).to have_attributes(state: "rejected", failure: nil)
    get run_path(apply)
    expect(card.at_css("a").text).to eq("Back to change ##{change.id} →")
  end

  it "lands on the new plan's run after Plan again, from a failed apply whose run names it" do
    apply = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "failed", failure_reason: "exit_status",
                        exit_status: 1, started_at: 2.minutes.ago, finished_at: 1.minute.ago, **Run.starter_columns(operator))
    change.update!(state: "failed", apply_run: apply, merge_sha: "c" * 40, failure: "terraform exited with status 1")
    get run_path(apply)
    expect(card.text.squish).to include("Failed", "terraform exited with status 1")
    expect(card.at_css("a").text).to eq("Plan again on change ##{change.id} →")

    post plan_again_change_request_path(change)
    propose = change.reload.latest_run
    expect(propose).to have_attributes(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id })
    expect(response).to redirect_to(run_path(propose))
    follow_redirect!
    expect(card.text.squish).to include("Opening the pull request and planning it", "Back to change ##{change.id} →")

    post plan_again_change_request_path(change) # nothing started: the change's page says so
    expect(response).to redirect_to(change_request_path(change))
  end

  it "says on the change's page and the run's that the apply waits for Infra CI, until it merges" do
    apply = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "running",
                        started_at: 1.minute.ago, summary: change.ci_wait_note, **Run.starter_columns(operator))
    change.update!(state: "applying", apply_run: apply, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_at: Time.current, approved_by_label: operator.email)
    get change_request_path(change)
    dump("change-waiting-for-ci")
    expect(page.at_css("section[aria-label=State]").text.squish).to include("Approved: waiting for Infra CI on pull request #7")
    expect(page.at_css("section[aria-labelledby=apply_heading]").text.squish).to include("Waiting for Infra CI to pass on pull request #7, then merging and applying.")
    expect(page.css("turbo-cable-stream-source").size).to eq(1) # live: it moves on by itself
    get run_path(apply)
    expect(card.text.squish).to include("Approved: waiting for Infra CI on pull request #7")
    apply.update!(summary: "1 to add.") # merged: planning and applying
    get change_request_path(change)
    expect(page.at_css("section[aria-label=State]").text.squish).to include("Approved: merging and applying")
  end

  it "shows a run with no change, or one whose change is gone, without the change's card" do
    run = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(operator))
    get run_path(run)
    expect(card).to be_nil
    run.update!(parameters: { "root" => "legacy/fleet", "change_request" => 0 })
    get run_path(run)
    expect(card).to be_nil
  end

  it "lands on the change's page when an action left no run, which none does today" do
    allow_any_instance_of(ChangeRequest).to receive(:approve!).and_return(true)
    post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash }
    expect(response).to redirect_to(change_request_path(change))
  end
end
