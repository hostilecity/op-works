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

  it "renames the change's own open pull request, and refuses another's or a closed one (ACCESS-V3)" do
    ours = { head: { ref: "console/change-1", repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" }, state: "open", merged: false, html_url: "https://github.com/hostilecity/op-works/pull/7" }
    read = stub_request(:get, "#{api}/pulls/7").to_return(status: 200, body: ours.to_json)
    rename = stub_request(:patch, "#{api}/pulls/7").with(body: { title: "New title", body: "b" }.to_json).to_return(status: 200, body: "{}")
    expect(client.update_pull(7, branch: "console/change-1", title: "New title", body: "b")).to eq(number: 7, url: "https://github.com/hostilecity/op-works/pull/7")
    expect([ read, rename ]).to all(have_been_requested)
    expect { client.update_pull(7, branch: "console/change-2", title: "t", body: "b") }.to raise_error(Runs::Failure, /isn't the change's own/)
    stub_request(:get, "#{api}/pulls/7").to_return(status: 200, body: ours.merge(state: "closed").to_json)
    expect { client.update_pull(7, branch: "console/change-1", title: "t", body: "b") }.to raise_error(Runs::Final, "pull request #7 was closed on GitHub: make a new request if it's still needed")
    stub_request(:get, "#{api}/pulls/7").to_return(status: 200, body: ours.to_json)
    stub_request(:patch, "#{api}/pulls/7").to_return(status: 422, body: { message: "Validation Failed" }.to_json)
    expect { client.update_pull(7, branch: "console/change-1", title: "t", body: "b") }.to raise_error(Runs::Failure, "GitHub wouldn't update pull request #7 (HTTP 422: Validation Failed)")
  end

  it "reads only the required workflows, by their files, on the change's own pull request, with what a fine-grained token can have" do
    sha = "b" * 40
    url = ->(file) { "#{api}/actions/workflows/#{file}/runs?head_sha=#{sha}&branch=console%2Fchange-1&event=pull_request&per_page=100" }
    run = lambda do |status, conclusion = nil, **over|
      { status:, conclusion:, head_sha: sha, event: "pull_request", head_branch: "console/change-1", head_repository: { full_name: "hostilecity/op-works" } }.merge(over)
    end
    stub = lambda do |runs, status = 200, total: runs.size, console: [ run.("completed", "success") ]|
      stub_request(:get, url.("infra-ci.yml")).to_return(status:, body: { total_count: total, workflow_runs: runs }.to_json)
      stub_request(:get, url.("console-ci.yml")).to_return(status: 200, body: { total_count: console.size, workflow_runs: console }.to_json)
    end
    checks = -> { client.checks(sha, branch: "console/change-1") }

    expect(Integrations::Github::REQUIRED).to eq("Infra CI" => "infra-ci.yml", "Console CI" => "console-ci.yml") # branch protection's (ops-actions-lockdown.md)
    stub.([ run.("completed", "success"), run.("completed", "success") ])
    expect(checks.()).to eq(:passed)
    expect(client.check_states(sha, branch: "console/change-1")).to eq("Infra CI" => :passed, "Console CI" => :passed)
    # A fork's run of the same commit, whatever its state, neither passes nor blocks the change (R99-1).
    fork = run.("completed", "action_required", head_repository: { full_name: "someone/op-works" })
    stub.([ run.("completed", "success"), fork, run.("completed", "cancelled", head_branch: "other"), run.("completed", "failure", event: "push") ])
    expect(checks.()).to eq(:passed)
    stub.([ fork ])
    expect(checks.()).to eq(:pending) # Console CI passed, Infra CI not started
    stub.([ fork ], console: [])
    expect(checks.()).to eq(:missing) # neither has a run of its own yet: GitHub hasn't started them
    %w[queued in_progress waiting requested].each do |status|
      stub.([ run.(status) ])
      expect(checks.()).to eq(:pending)
    end
    stub.([ run.("completed", "success") ], console: [ run.("in_progress") ])
    expect(checks.()).to eq(:pending) # Infra CI passed, Console CI still running: GitHub would refuse the merge
    # A whole run passes only on success: skipped means nothing ran (R99-2).
    %w[failure skipped neutral action_required timed_out startup_failure].each do |conclusion|
      stub.([ run.("completed", "success"), run.("completed", conclusion) ])
      expect(checks.()).to eq([ :failed, [ "Infra CI" ] ])
    end
    stub.([ run.("completed", "failure") ], console: [ run.("in_progress") ])
    expect(checks.()).to eq([ :failed, [ "Infra CI" ] ]) # a failure first, whatever still runs
    stub.([ run.("completed", "failure") ], console: [ run.("completed", "cancelled") ])
    expect(checks.()).to eq([ :failed, [ "Infra CI", "Console CI" ] ])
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
    # GitHub's definite no, as while a required check runs (review of #253): refused, nothing merged.
    stub_request(:put, "#{api}/pulls/7/merge").to_return(status: 405, body: { message: "Pull Request is not mergeable" }.to_json)
    expect { client.merge(7, sha: "b" * 40, title: "t") }.to raise_error(Integrations::Github::MergeRefused, "GitHub refused to merge pull request #7 (HTTP 405: Pull Request is not mergeable)")
    stub_request(:put, "#{api}/pulls/7/merge").to_return(status: 422, body: "<html>")
    expect { client.merge(7, sha: "b" * 40, title: "t") }.to raise_error(Integrations::Github::MergeRefused, "GitHub refused to merge pull request #7 (HTTP 422)")
    stub_request(:put, "#{api}/pulls/7/merge").to_return(status: 502, body: { message: "Bad Gateway" }.to_json)
    expect { client.merge(7, sha: "b" * 40, title: "t") }.to raise_error(Runs::Failure, "GitHub wouldn't merge pull request #7 (HTTP 502: Bad Gateway)")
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
