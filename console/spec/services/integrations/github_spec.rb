require "rails_helper"

# The worker's GitHub client for changes (P2-APPROVE-APPLY): every failure is a Runs::Failure with GitHub's short reason.
RSpec.describe Integrations::Github do
  let(:token) { "github_pat_#{'g' * 40}" }
  let(:client) { described_class.new(repository: "hostilecity/op-works", token:) }
  let(:api) { "https://api.github.com/repos/hostilecity/op-works" }

  it "opens a pull request to main, and says why when GitHub won't" do
    stub_request(:post, "#{api}/pulls").with(headers: { "Authorization" => "Bearer #{token}", "X-GitHub-Api-Version" => "2022-11-28" })
      .to_return(status: 201, body: { number: 7, html_url: "https://github.com/hostilecity/op-works/pull/7" }.to_json)
    expect(client.open_pull(branch: "console/change-1", title: "t", body: "b")).to eq(number: 7, url: "https://github.com/hostilecity/op-works/pull/7")
    stub_request(:post, "#{api}/pulls").to_return(status: 403, body: "<html>no</html>")
    expect { client.open_pull(branch: "b", title: "t", body: "b") }.to raise_error(Runs::Failure, "GitHub wouldn't open the pull request (HTTP 403)")
    stub_request(:post, "#{api}/pulls").to_raise(SocketError)
    expect { client.open_pull(branch: "b", title: "t", body: "b") }.to raise_error(Runs::Failure, /\AGitHub: couldn't reach api.github.com/)
  end

  it "reads only Infra CI's workflow, by its file, on the change's own pull request, with what a fine-grained token can have" do
    sha = "b" * 40
    url = "#{api}/actions/workflows/infra-ci.yml/runs?head_sha=#{sha}&branch=console%2Fchange-1&event=pull_request&per_page=100"
    stub = ->(runs, status = 200, total: runs.size) { stub_request(:get, url).to_return(status:, body: { total_count: total, workflow_runs: runs }.to_json) }
    run = lambda do |status, conclusion = nil, **over|
      { status:, conclusion:, head_sha: sha, event: "pull_request", head_branch: "console/change-1", head_repository: { full_name: "hostilecity/op-works" } }.merge(over)
    end
    checks = -> { client.checks(sha, branch: "console/change-1") }

    stub.([ run.("completed", "success"), run.("completed", "success") ])
    expect(checks.()).to eq(:passed)
    # A fork's run of the same commit, whatever its state, neither passes nor blocks the change (R99-1).
    fork = run.("completed", "action_required", head_repository: { full_name: "someone/op-works" })
    stub.([ run.("completed", "success"), fork, run.("completed", "cancelled", head_branch: "other"), run.("completed", "failure", event: "push") ])
    expect(checks.()).to eq(:passed)
    stub.([ fork ])
    expect(checks.()).to eq(:missing) # none of its own yet: GitHub hasn't started them
    stub.([])
    expect(checks.()).to eq(:missing)
    %w[queued in_progress waiting requested].each do |status|
      stub.([ run.(status) ])
      expect(checks.()).to eq(:pending)
    end
    # A whole run passes only on success: skipped means nothing ran (R99-2).
    %w[failure skipped neutral action_required timed_out startup_failure].each do |conclusion|
      stub.([ run.("completed", "success"), run.("completed", conclusion) ])
      expect(checks.()).to eq([ :failed, [ "Infra CI" ] ])
    end
    stub.([ run.("completed", "success"), run.("completed", "cancelled") ])
    expect(checks.()).to eq([ :failed, [ "Infra CI" ], :cancelled ])
    stub.([ run.("completed", "success") ], total: 101) # more than one page: nothing is assumed (R99-4)
    expect { checks.() }.to raise_error(Runs::Failure, "GitHub has more runs of Infra CI on bbbbbbb than one page: nothing was merged")
    stub.([], 404)
    expect { checks.() }.to raise_error(Runs::Failure, "GitHub wouldn't read the checks on bbbbbbb (HTTP 404)")
  end

  it "merges only the given head, and refuses an answer without a merge commit" do
    stub_request(:put, "#{api}/pulls/7/merge").with(body: { sha: "b" * 40, merge_method: "merge", commit_title: "t" }.to_json)
      .to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json)
    expect(client.merge(7, sha: "b" * 40, title: "t")).to eq("c" * 40)
    stub_request(:put, "#{api}/pulls/7/merge").to_return(status: 405, body: { message: "Pull Request is not mergeable" }.to_json)
    expect { client.merge(7, sha: "b" * 40, title: "t") }.to raise_error(Runs::Failure, "GitHub wouldn't merge pull request #7 (HTTP 405: Pull Request is not mergeable)")
    stub_request(:put, "#{api}/pulls/7/merge").to_return(status: 200, body: { merged: true, sha: "nope" }.to_json)
    expect { client.merge(7, sha: "b" * 40, title: "t") }.to raise_error(Runs::Failure, "GitHub gave no merge commit")
    stub_request(:put, "#{api}/pulls/7/merge").to_return(status: 409, body: { message: "Head branch was modified" }.to_json)
    expect { client.merge(7, sha: "b" * 40, title: "t") }.to raise_error(Integrations::Github::HeadMoved)
  end

  it "tells whether a pull request was merged at a given head" do
    reply = ->(body, status = 200) { stub_request(:get, "#{api}/pulls/7").to_return(status:, body: body.to_json) }
    reply.(merged: true, head: { sha: "b" * 40 }, merge_commit_sha: "c" * 40)
    expect(client.merged_commit(7, head: "b" * 40)).to eq("c" * 40)
    expect(client.merged_commit(7, head: "d" * 40)).to be_nil
    reply.(merged: false, head: { sha: "b" * 40 }, merge_commit_sha: "c" * 40) # GitHub's test merge, not a merge
    expect(client.merged_commit(7, head: "b" * 40)).to be_nil
    reply.({ message: "Not Found" }, 404)
    expect { client.merged_commit(7, head: "b" * 40) }.to raise_error(Runs::Failure, "GitHub wouldn't read pull request #7 (HTTP 404: Not Found)")
  end
end
