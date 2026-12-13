require "rails_helper"

# Closing a released tenant change's pull request (ACCESS-SEGMENTS part 5): only the worker holds GitHub's token.
RSpec.describe Runs::PullCloseJob do
  let(:operator) { create(:operator) }
  let(:token) { "github_pat_#{'g' * 40}" }
  let(:api) { "https://api.github.com/repos/hostilecity/op-works/pulls/42" }
  let(:change) do
    ChangeRequest.create!(project: "network", title: "Create tenant fleet", kind: "tenant", state: "rejected", pr_number: 42,
                          files: [ { "tenants" => { "project" => "fleet", "step" => "remove", "entries" => [] } } ], **ChangeRequest.requested_by(operator))
  end

  before { Integration.transaction { Integration.for("github").change!(settings: { repository: "hostilecity/op-works" }, secret: token, actor: operator) } }

  def close(change = self.change)
    run = Runs.start!(job_type: "pull_close", parameters: { change_request: change.id }, actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  before { change.update!(branch: "console/change-#{change.id}") }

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
    expect(run.log_lines.pluck(:text).join).not_to include(token)

    pull(state: "closed")
    expect(close.summary).to eq("Pull request #42 was closed already.")
    pull(merged: true, state: "closed")
    expect(close.summary).to eq("Pull request #42 is merged on GitHub: left as it is.")
  end

  it "fails when GitHub refuses, and refuses a change without a pull request or merged, or GitHub not set up" do
    pull
    stub_request(:patch, api).to_return(status: 403, body: { message: "Resource not accessible by personal access token" }.to_json)
    expect(close).to have_attributes(state: "failed", failure_reason: "error")
    stub_request(:get, api).to_return(status: 404, body: { message: "Not Found" }.to_json)
    expect(close).to have_attributes(state: "failed", failure_reason: "error")

    change.update!(pr_number: nil)
    expect(close).to have_attributes(state: "failed", failure_reason: "refused")
    change.update!(pr_number: 42, merge_sha: "d" * 40, merged_at: Time.current)
    expect(close).to have_attributes(state: "failed", failure_reason: "refused")

    Integration.for("github").update!(credential_box: nil, credential_set_at: nil)
    change.update!(merge_sha: nil, merged_at: nil)
    expect(close).to have_attributes(state: "failed", failure_reason: "error")
  end

  it "closes only the change's own pull request: its branch, in this repository, into main, and only for a tenant change (review of #232)" do
    patch = stub_request(:patch, api).to_return(status: 200, body: "{}")
    [ { head: "feature" }, { repo: "someone/op-works" }, { base: "release" } ].each do |other|
      pull(**other)
      expect(close.log_lines.pluck(:text).last).to eq("Failed: pull request #42 isn't the change's own (from console/change-#{change.id} in hostilecity/op-works into main): nothing was closed")
    end
    expect(patch).not_to have_been_requested

    change.update_columns(kind: "access")
    expect(close).to have_attributes(state: "failed", failure_reason: "refused")
  end

  it "fails when the saved token can't be opened" do
    allow_any_instance_of(Integration).to receive(:credential).and_raise(CredentialBox::Unreadable)
    expect(close).to have_attributes(state: "failed", failure_reason: "error")
  end
end
