require "rails_helper"

# Approving a change in the browser: its page stays, with its steps (CHANGE-STEPS). The apply run's page, opened from it,
# stays open when the run fails (owner, 2026-12-14), its header replaced live (Run#broadcast_state) with why and the way back to the change, named for what it waits for.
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
    stub_ci([ { status: "completed", conclusion: "failure" } ], workflows: { "console-ci.yml" => [ ci_passed ] })
  end

  # What Run#broadcast_state delivers to the run's page: its header and its change's card, replaced.
  def broadcast_state(run)
    %w[header change].each do |part|
      html = ApplicationController.render(partial: "runs/#{part}", locals: { run: })
      stream = %(<turbo-stream action="replace" target="run_#{run.id}_#{part}"><template>#{html}</template></turbo-stream>)
      page.execute_script("document.body.insertAdjacentHTML('beforeend', arguments[0])", stream)
    end
  end

  it "stays on the change, and keeps the apply run open when the apply is refused (CI failed), with why and the way back to approve again" do
    visit change_request_path(change)
    fill_in "Authenticator code", with: totp_code(@secret)
    click_on "Approve"

    apply = change.reload.apply_run
    expect(page).to have_text("Approved. The worker merges the pull request and applies the merged commit.")
    expect(page).to have_current_path(change_request_path(change))
    expect(page).to have_css("#change_steps li", text: "Final checks")
    visit run_path(apply)
    within("#run_change") { expect(page).to have_text("Approved: merging and applying").and have_link("Back to change ##{change.id} →") }

    Runs::ApplyJob.perform_now(apply.id)
    broadcast_state(apply.reload)
    expect(page).to have_css("#run_#{apply.id}_header", text: "The change was refused before anything changed.")
    expect(page).to have_current_path(run_path(apply)) # no jump away from the failed run
    within("#run_change") do
      expect(page).to have_text("Waiting for your approval").and have_text("Infra CI failed on pull request #7: nothing was merged.")
      click_on "Review and approve change ##{change.id} →"
    end

    expect(page).to have_current_path(change_request_path(change))
    expect(page).to have_css("#change_notice", text: "approve again once it passes, or reject the change")
    expect(page).to have_field("Authenticator code")

    # Reject sits in Approve's row but is a form of its own, so it needs no code; it asks first.
    dismiss_confirm("Reject this change? Nothing will be done.") { click_on "Reject" }
    expect(change.reload.state).to eq("waiting_for_approval")
    accept_confirm { click_on "Reject" }
    expect(page).to have_css("#change_status", text: "Rejected")

    # Opened while the page is live, Technical details stays open through a refresh.
    find("#technical_details summary").click
    page.execute_script("Turbo.session.refresh(document.baseURI)")
    page.execute_script("document.querySelector('#technical_details').dataset.seen = '1'")
    expect(page).to have_css("#technical_details:not([data-seen])[open]")
  end
end
