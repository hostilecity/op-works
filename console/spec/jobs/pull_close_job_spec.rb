require "rails_helper"

# Closing the pull request of a change closed unmerged, of any kind (ACCESS-SEGMENTS part 5, CHANGE-PR-CLEANUP): only the
# worker holds the GitHub App's key, minting a token for the close alone, and it says why on the pull request first.
RSpec.describe Runs::PullCloseJob do
  let(:operator) { create(:operator) }
  let(:token) { infrastructure_token("push") }
  let(:api) { "https://api.github.com/repos/hostilecity/op-works/pulls/42" }
  let(:comments) { "https://api.github.com/repos/hostilecity/op-works/issues/42/comments" }
  let(:change) do
    ChangeRequest.create!(root: "network", title: "Create tenant fleet", kind: "tenant", state: "rejected", pr_number: 42,
                          files: [ { "tenants" => { "tenant" => "fleet", "step" => "remove", "entries" => [] } } ], **ChangeRequest.requested_by(operator))
  end

  before { infrastructure_app!("hostilecity/op-works", actor: operator) }

  def close(change = self.change)
    run = Runs.start!(job_type: "pull_close", parameters: { change_request: change.id }, actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  before do
    change.update!(branch: "console/change-#{change.id}")
    stub_request(:post, comments).to_return(status: 201, body: "{}")
    stub_request(:get, "#{comments}?per_page=100").to_return(status: 200, body: "[]")
  end

  def pull(merged: false, state: "open", head: "console/change-#{change.id}", repo: "hostilecity/op-works", base: "main")
    stub_request(:get, api).to_return(status: 200, body: { merged:, state:, head: { ref: head, repo: { full_name: repo } }, base: { ref: base } }.to_json,
                                      headers: { "Content-Type" => "application/json" })
  end

  it "closes an open pull request, and leaves a closed or merged one as it is, never logging the token" do
    pull
    patch = stub_request(:patch, api).with(body: { state: "closed" }.to_json, headers: { "Authorization" => "Bearer #{token}" }).to_return(status: 200, body: "{}")
    run = close
    expect(run).to have_attributes(state: "succeeded", summary: "Closed pull request #42: change ##{change.id} was rejected.")
    expect(patch).to have_been_requested
    note = "Closed by the Homelab Cloud console: change ##{change.id} was rejected in the console. Nothing of it was merged; its branch is left as it is."
    expect(a_request(:post, comments).with(body: { body: note }.to_json)).to have_been_made.once
    expect(run.log_lines.pluck(:text).join).not_to include(token)

    pull(state: "closed")
    expect(close.summary).to eq("Pull request #42 was closed already.")
    # Merged on GitHub while the console has it unmerged (review of #273): nothing closed, and the run fails, loudly.
    pull(merged: true, state: "closed")
    run = close
    expect(run).to have_attributes(state: "failed", failure_reason: "error")
    expect(run.log_lines.last.text).to eq("Failed: pull request #42 is merged on GitHub, but change ##{change.id} is rejected and unmerged in the console: " \
                                          "main holds its files. Check main and the instance, and settle it by hand")

    # Said already (a close that failed after its comment, or a sweep at the same time): not said again.
    pull
    stub_request(:get, "#{comments}?per_page=100").to_return(status: 200, body: [ { body: "Closed by the Homelab Cloud console: change ##{change.id} was rejected in the console." } ].to_json)
    expect(close).to have_attributes(state: "succeeded")
    expect(a_request(:post, comments)).to have_been_made.once
    stub_request(:get, "#{comments}?per_page=100").to_return(status: 200, body: "<html>") # unread: said again
    expect(close).to have_attributes(state: "succeeded")
    expect(a_request(:post, comments)).to have_been_made.twice
  end

  it "fails when GitHub refuses, and refuses a change without a pull request or merged, or GitHub not set up" do
    pull
    stub_request(:patch, api).to_return(status: 403, body: { message: "Resource not accessible by integration" }.to_json)
    expect(close).to have_attributes(state: "failed", failure_reason: "error")
    stub_request(:get, api).to_return(status: 404, body: { message: "Not Found" }.to_json)
    expect(close).to have_attributes(state: "failed", failure_reason: "error")

    change.update!(pr_number: nil)
    expect(close).to have_attributes(state: "failed", failure_reason: "refused")
    change.update!(pr_number: 42, merge_sha: "d" * 40, merged_at: Time.current)
    expect(close).to have_attributes(state: "failed", failure_reason: "refused")

    Integration.for("github_app").update!(credential_box: nil, credential_set_at: nil)
    change.update!(merge_sha: nil, merged_at: nil)
    expect(close).to have_attributes(state: "failed", failure_reason: "error")
  end

  it "closes with a token minted for it alone, and fails, touching nothing, when the app lacks a permission it asks for" do
    pull
    patch = stub_request(:patch, api).to_return(status: 200, body: "{}")
    expect(close).to have_attributes(state: "succeeded")
    expect(infrastructure_token_request("op-works", "contents" => "write", "pull_requests" => "write")).to have_been_made.once
    stub_request(:post, "https://api.github.com/app/installations/#{GithubAppSupport::INFRASTRUCTURE_INSTALLATION}/access_tokens")
      .to_return(status: 422, body: { message: "The permissions requested are not granted to this installation." }.to_json)
    run = close
    expect(run).to have_attributes(state: "failed", failure_reason: "error")
    expect(run.log_lines.pluck(:text).last).to eq("Failed: GitHub wouldn't mint an installation token for hostilecity/op-works (HTTP 422: The permissions requested are not granted to this installation.)")
    expect(patch).to have_been_requested.once
  end

  it "closes only the change's own pull request: its branch, in this repository, into main (review of #232)" do
    patch = stub_request(:patch, api).to_return(status: 200, body: "{}")
    [ { head: "feature" }, { repo: "someone/op-works" }, { base: "release" } ].each do |other|
      pull(**other)
      expect(close.log_lines.pluck(:text).last).to eq("Failed: pull request #42 isn't the change's own (from console/change-#{change.id} in hostilecity/op-works into main): nothing was closed")
    end
    expect(patch).not_to have_been_requested
    expect(a_request(:post, comments)).not_to have_been_made
  end

  it "closes any kind's pull request, says who superseded it, and closes even when GitHub refuses the comment (CHANGE-PR-CLEANUP)" do
    later = ChangeRequest.create!(root: "network", title: "Expose https on web", kind: "access", pr_number: 266,
                                  files: [ { "delete" => "tf-config/projects/network/access_web.tf" } ], **ChangeRequest.requested_by(operator))
    change.update_columns(kind: "access", state: "superseded", superseded_by_id: later.id, files: [ { "delete" => "tf-config/projects/network/access_web.tf" } ])
    pull
    stub_request(:post, comments).to_return(status: 403, body: { message: "Resource not accessible by integration" }.to_json)
    patch = stub_request(:patch, api).to_return(status: 200, body: "{}")
    expect(close).to have_attributes(state: "succeeded", summary: "Closed pull request #42: change ##{change.id} was superseded.")
    expect(patch).to have_been_requested
    note = "Closed by the Homelab Cloud console: change ##{change.id} was superseded by #266 (change ##{later.id}). Nothing of it was merged; its branch is left as it is."
    expect(a_request(:post, comments).with(body: { body: note }.to_json)).to have_been_made

    stub_request(:post, comments).to_raise(Errno::ECONNRESET)
    later.update_columns(pr_number: nil)
    expect(close).to have_attributes(state: "succeeded")
    expect(change.pull_close_note).to include("was superseded by change ##{later.id}.")
  end

  it "refuses a change that can still go on: Plan again keeps its pull request open (CHANGE-PR-CLEANUP)" do
    change.update_columns(kind: "access", state: "failed", replan_head_sha: "b" * 40, files: [ { "delete" => "tf-config/projects/network/access_web.tf" } ])
    run = close
    expect(run).to have_attributes(state: "failed", failure_reason: "refused")
    expect(run.log_lines.pluck(:text).last).to eq("Failed: change ##{change.id} can still go on: its pull request stays open")
    expect(change.tap { _1.update_columns(replan_head_sha: nil) }.pull_close_note).to include("was failed and can't go on.")
  end

  it "fails when the saved key can't be opened, as when its repository was changed without it, calling GitHub for nothing" do
    allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
    expect(close).to have_attributes(state: "failed", failure_reason: "error")
    allow_any_instance_of(Integration).to receive(:credential).and_call_original
    Integration.for("github_app").update_columns(settings: { "app_id" => "1048213", "repository" => "example-org/other" })
    run = close
    expect(run).to have_attributes(state: "failed", failure_reason: "error")
    expect(run.log_lines.pluck(:text).last).to eq("Failed: GitHub's saved private key can't be opened by this worker: save it again in Settings, Integrations")
    expect(a_request(:any, /api.github.com/)).not_to have_been_made
  end
end
