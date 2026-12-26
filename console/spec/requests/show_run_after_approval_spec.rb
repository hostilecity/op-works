require "rails_helper"

# Approving a change, and every other way on from its page that starts a run, lands on the change's page, whose steps
# follow the run live (CHANGE-STEPS; owner, 2026-12-21). The run's own page has its log and why it failed, with a link
# back to the change named for what it waits for next. An apply refused because CI failed says so, there and on the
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


  it "lands on the change, and the apply run stays put when CI failed: its log and why, and the way back to approve again" do
    post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash }
    apply = change.reload.apply_run
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Approved. The worker merges the pull request and applies the merged commit.")

    follow_redirect!
    expect(page.at_css("#step_final_checks").text.squish).to eq("Not started: Final checks")
    get run_path(apply)
    expect(page.at_css("#run_#{apply.id}_header").text.squish).to start_with("Change ##{change.id} Carry out change ##{change.id}").and end_with("Queued")
    expect(card.text.squish).to eq("Part of Create stg-fleet In progress")
    expect(page.css("turbo-cable-stream-source").size).to eq(2) # the header with its change, and the log, live
    expect(page.at_css("[aria-live=polite] #run_#{apply.id}_header")).to be_present # the state line is read out
    expect(page.at_css("[aria-live] #run_change")).to be_nil # its long reason isn't (review of #253)

    stub_ci([ { status: "completed", conclusion: "failure" } ], workflows: { "console-ci.yml" => [ ci_passed ] })
    Runs::ApplyJob.perform_now(apply.id)
    get run_path(apply)
    dump("run-failed-apply")
    expect(page.at_css("#run_#{apply.id}_header").text.squish).to include("Couldn't carry out change ##{change.id} Started by", "Didn't finish")
    expect(page.at_css("#run_details").text.squish).to include("The change was refused before anything changed")
    why = "Infra CI failed on pull request #7: nothing was merged. Its log on GitHub says why. " \
          "The change waits for your approval again: re-run it in GitHub if it was a flake and approve again once it passes, or reject the change."
    expect(page.css("#run_#{apply.id}_log li").map(&:text).last).to eq("Failed: #{why}")
    expect(page.at_css("#run_#{apply.id}_header #run_failure strong").text).to eq(why)
    expect(card.text.squish).to eq("Part of Create stg-fleet Needs you")
    expect(card.at_css("a")["href"]).to eq(change_request_path(change))

    get change_request_path(change) # the change says why it waits again, and takes the same plan's approval
    expect(page.at_css("#change_status").text).to eq("Needs you")
    expect(page.at_css("#change_notice").text.squish).to eq("Tests failed, so nothing was done. #{why} View log")
    expect(page.at_css("#approve_change[data-second-factor]")).to be_present

    get run_path(plan_run) # an older run of the change doesn't speak for the newer one
    expect(card.text.squish).to eq("Part of Create stg-fleet Needs you")
    expect(response.body).not_to include("Infra CI failed")

    post reject_change_request_path(change)
    expect(change.reload).to have_attributes(state: "rejected", failure: nil)
    get run_path(apply)
    expect(card.text.squish).to eq("Part of Create stg-fleet Rejected")
  end

  it "lands on the change after Plan again, from a failed apply whose run names it" do
    apply = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "failed", failure_reason: "exit_status",
                        exit_status: 1, started_at: 2.minutes.ago, finished_at: 1.minute.ago, **Run.starter_columns(operator))
    change.update!(state: "failed", apply_run: apply, merge_sha: "c" * 40, failure: "terraform exited with status 1")
    get run_path(apply)
    expect(card.text.squish).to eq("Part of Create stg-fleet Create stg-fleet didn't finish")

    post plan_again_change_request_path(change)
    propose = change.reload.latest_run
    expect(propose).to have_attributes(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id })
    expect(response).to redirect_to(change_request_path(change))
    follow_redirect!
    expect(page.at_css("#change_status").text).to eq("Checking")
    get run_path(propose)
    expect(card.text.squish).to eq("Part of Create stg-fleet Checking")

    post plan_again_change_request_path(change) # nothing started: the change's page says so
    expect(response).to redirect_to(change_request_path(change))
  end

  it "says on the change's page and the run's that the apply waits for CI, and offers Cancel meanwhile, which stops it" do
    said = "Waiting for CI on pull request #7: Infra CI running."
    apply = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "running",
                        started_at: 1.minute.ago, summary: said, ci_wait: { "state" => "pending", "said" => said }, parked_until: 20.seconds.from_now,
                        heartbeat_at: 20.seconds.from_now, **Run.starter_columns(operator))
    change.update!(state: "applying", apply_run: apply, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_at: Time.current, approved_by_label: operator.email)
    get change_request_path(change)
    dump("change-waiting-for-ci")
    expect(page.at_css("#change_status").text).to eq("Final checks")
    expect(page.at_css("#change_progress p").text.squish).to eq("Waiting for tests to pass. Nothing has been done yet.")
    expect(page.css("turbo-cable-stream-source").size).to eq(2) # live: it moves on by itself
    expect(page.at_css("#change_progress form")["action"]).to eq(reject_change_request_path(change))
    expect(page.at_css("#change_progress button").text).to eq("Cancel") # it was approved, so it isn't rejected now
    expect(page.at_css("#change_progress form")["data-turbo-confirm"]).to start_with("Cancel this change?")
    get run_path(apply)
    expect(card.text.squish).to eq("Part of Create stg-fleet Final checks")
    first = ChangeRequest.create!(root: "legacy/fleet", title: "Resize web-1", kind: "resize", files: [ { "write" => change.files.first["write"].merge("name" => "web-1") } ], state: "rejected", **ChangeRequest.requested_by(operator))
    ahead = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => first.id }, root: "legacy/fleet", state: "running", **Run.starter_columns(operator))
    apply.update!(ci_wait: { "state" => "behind", "said" => "Waiting for #{ahead.title}, started earlier, to end first." })
    get change_request_path(change)
    expect(page.at_css("#change_progress p").text.squish).to eq("Waiting for Resize web-1 to finish.")
    ahead.update!(parameters: {})
    get change_request_path(change)
    expect(page.at_css("#change_progress p").text.squish).to eq("Waiting for an earlier change to finish.")

    post reject_change_request_path(change)
    expect(flash[:notice]).to eq("Rejected. A worker run closes its pull request on GitHub.")
    expect(change.reload.state).to eq("rejected")
    expect(apply.reload).to have_attributes(state: "cancelled", failure_reason: "rejected")
    get run_path(apply)
    expect(page.at_css("#run_#{apply.id}_header").text.squish).to include("Cancelled")
    expect(card.text.squish).to eq("Part of Create stg-fleet Rejected")

    other = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "running", **Run.starter_columns(operator))
    change.update!(state: "applying", apply_run: other) # merging now: not parked, so not offered
    get change_request_path(change)
    expect(page.at_css("#change_status").text).to eq("In progress")
    expect(page.css("form[action='#{reject_change_request_path(change)}']")).to be_empty
  end

  it "shows a run with no change, or one whose change is gone, without the change's card" do
    run = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", **Run.starter_columns(operator))
    get run_path(run)
    expect(card).to be_nil
    run.update!(parameters: { "root" => "legacy/fleet", "change_request" => 0 })
    get run_path(run)
    expect(card).to be_nil
  end
end
