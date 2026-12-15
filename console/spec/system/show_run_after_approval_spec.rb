require "rails_helper"

# Approving a change in the browser (owner, 2026-12-14): the apply run's page opens and stays open when the run fails,
# its header replaced live (Run#broadcast_state) with why and the way back to the change, named for what it waits for.
RSpec.describe "The run after approving a change", type: :system do
  include_context "terraform stand-ins" # the integrations an apply opens, set up
  let(:change) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Add stg-fleet", state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40,
                          pr_number: 7, branch: "console/change-1",
                          files: [ { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } ],
                          **ChangeRequest.requested_by(signed_in))
  end

  let(:signed_in) { Operator.find_by!(email: "operator@example.com") }

  before do
    sign_in_in_browser
    @secret = enrol_second_factor(signed_in).first
    runs = [ { status: "completed", conclusion: "failure", head_sha: "b" * 40, event: "pull_request", head_branch: "console/change-1", head_repository: { full_name: "hostilecity/op-works" } } ]
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/actions/workflows/infra-ci.yml/runs?head_sha=#{'b' * 40}&branch=console%2Fchange-1&event=pull_request&per_page=100")
      .to_return(status: 200, body: { total_count: 1, workflow_runs: runs }.to_json)
  end

  # What Run#broadcast_state delivers to the run's page: its header, replaced.
  def broadcast_state(run)
    html = ApplicationController.render(partial: "runs/header", locals: { run: })
    stream = %(<turbo-stream action="replace" target="run_#{run.id}_header"><template>#{html}</template></turbo-stream>)
    page.execute_script("document.body.insertAdjacentHTML('beforeend', arguments[0])", stream)
  end

  it "opens the apply run, and keeps it open when the apply is refused (Infra CI failed), with why and the way back to approve again" do
    visit change_request_path(change)
    fill_in "Second factor code", with: totp_code(@secret)
    click_on "Approve and apply"

    apply = change.reload.apply_run
    expect(page).to have_current_path(run_path(apply))
    expect(page).to have_text("Approved. The worker merges the pull request and applies the merged commit.")
    within("#run_change") { expect(page).to have_text("Approved: merging and applying").and have_link("Back to change ##{change.id} →") }

    Runs::ApplyJob.perform_now(apply.id)
    broadcast_state(apply.reload)
    expect(page).to have_css("#run_#{apply.id}_header", text: "The change was refused before anything changed.")
    expect(page).to have_current_path(run_path(apply)) # no jump away from the failed run
    within("#run_change") do
      expect(page).to have_text("Waiting for your approval").and have_text("Infra CI failed on pull request #7 (Infra CI)")
      click_on "Review and approve change ##{change.id} →"
    end

    expect(page).to have_current_path(change_request_path(change))
    expect(page).to have_css("section[aria-label=State]", text: "approve again once it passes, or reject the change")
    expect(page).to have_field("Second factor code")
  end
end
