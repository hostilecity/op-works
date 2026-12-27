require "rails_helper"

# The worker's GitHub client for changes (P2-APPROVE-APPLY): every failure is a Runs::Failure with GitHub's short reason.
# Most examples give it one token; the GitHub App's, minted for each use (GITHUB-APP-REPLACES-TOKEN), has its own.
RSpec.describe Integrations::Github do
  let(:token) { "ghs_#{'g' * 36}" }
  let(:client) { described_class.new(repository: "hostilecity/op-works", token:) }
  let(:api) { "https://api.github.com/repos/hostilecity/op-works" }

  describe "with the GitHub App" do
    let(:app) { Integrations::GithubApp.new(settings: { "app_id" => "1048213", "repository" => "hostilecity/op-works" }, key: GithubAppSupport.pem) }
    let(:client) { described_class.new(repository: "hostilecity/op-works", app:) }

    before { stub_infrastructure_tokens }

    it "mints a token for each use alone: Contents and Pull requests for pull requests, Actions and Metadata for CI" do
      ours = { head: { ref: "console/change-1", repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" }, state: "open", merged: false }
      stub_request(:get, "#{api}/pulls/7").with(headers: { "Authorization" => "Bearer #{infrastructure_token('push')}" }).to_return(status: 200, body: ours.to_json)
      stub_request(:get, "#{api}/issues/7/comments?per_page=100").to_return(status: 200, body: "[]")
      stub_request(:post, "#{api}/issues/7/comments").to_return(status: 201, body: "{}")
      stub_request(:patch, "#{api}/pulls/7").to_return(status: 200, body: "{}")
      expect(client.close_pull(7, branch: "console/change-1", comment: "Closed by the Homelab Cloud console: x")).to eq(:closed)
      push = infrastructure_token_request("op-works", "contents" => "write", "pull_requests" => "write")
      expect(push).to have_been_made.once # one use, one token, for its four calls
      expect(token_revocation("push")).to have_been_made.once
      stub_ci([ { status: "completed", conclusion: "success" } ])
      expect(client.checks("b" * 40, branch: "console/change-1")).to eq(:passed)
      expect(infrastructure_token_request("op-works", "actions" => "read", "metadata" => "read")).to have_been_made.once
      expect(push).to have_been_made.once
    end

    it "reads a pull request with Pull requests, read only, revokes each use's token after it, and refuses a use inside one that holds less" do
      stub_request(:get, "#{api}/pulls/42").with(headers: { "Authorization" => "Bearer #{infrastructure_token('pull_read')}" })
                                          .to_return(status: 200, body: { merged: true, head: { sha: "b" * 40 }, merge_commit_sha: "c" * 40 }.to_json)
      expect(client.merged_commit(42, head: "b" * 40)).to eq("c" * 40)
      expect(client.merged_head(42)).to eq("b" * 40)
      expect(client.pull_conflicted?(42)).to be(false)
      expect(token_revocation("pull_read")).to have_been_made.times(3)
      expect { client.send(:using, Integrations::GithubApp::PULL_READ) { client.send(:using, Integrations::GithubApp::PUSH) { nil } } }
        .to raise_error(ArgumentError, /inside one holding/)
      expect(client.send(:using, Integrations::GithubApp::PUSH) { client.send(:using, Integrations::GithubApp::PULL_READ) { :held } }).to eq(:held) # write holds read
      stub_request(:delete, "https://api.github.com/installation/token").to_raise(SocketError)
      expect(client.merged_head(42)).to eq("b" * 40) # a revocation GitHub can't be reached for changes nothing: the token expires within the hour
    end

    it "fails, calling nothing else, when GitHub won't mint a token with the permissions a use needs" do
      stub_request(:post, "https://api.github.com/app/installations/#{GithubAppSupport::INFRASTRUCTURE_INSTALLATION}/access_tokens")
        .to_return(status: 422, body: { message: "The permissions requested are not granted to this installation." }.to_json)
      expect { client.merge(7, sha: "b" * 40, title: "t") }
        .to raise_error(Runs::Failure, "GitHub wouldn't mint an installation token for hostilecity/op-works (HTTP 422: The permissions requested are not granted to this installation.)")
      expect { client.check_states("b" * 40, branch: "console/change-1") }.to raise_error(Runs::Failure, /wouldn't mint an installation token/)
      expect(a_request(:any, %r{\A#{api}/(pulls|actions)})).not_to have_been_made
      stub_infrastructure_tokens
      stub_request(:put, "#{api}/pulls/7/merge").to_return(status: 403, body: { message: "Resource not accessible by integration" }.to_json)
      expect { client.merge(7, sha: "b" * 40, title: "t") }.to raise_error(Runs::Failure, "GitHub wouldn't merge pull request #7 (HTTP 403: Resource not accessible by integration)")
    end
  end

  it "opens a pull request to main, and says why when GitHub won't" do
    stub_request(:post, "#{api}/pulls").with(headers: { "Authorization" => "Bearer #{token}", "X-GitHub-Api-Version" => "2022-11-28" })
      .to_return(status: 201, body: { number: 7, html_url: "https://github.com/hostilecity/op-works/pull/7" }.to_json)
    expect(client.open_pull(branch: "console/change-1", title: "t", body: "b")).to eq(number: 7, url: "https://github.com/hostilecity/op-works/pull/7")
    stub_request(:post, "#{api}/pulls").to_return(status: 403, body: "<html>no</html>")
    expect { client.open_pull(branch: "b", title: "t", body: "b") }.to raise_error(Runs::Failure, "GitHub wouldn't open the pull request (HTTP 403)")
    stub_request(:post, "#{api}/pulls").to_raise(SocketError)
    expect { client.open_pull(branch: "b", title: "t", body: "b") }.to raise_error(Runs::Failure, /\AGitHub: couldn't reach api.github.com/)
  end

  it "uses the branch's open pull request when GitHub opened it and its answer was lost" do
    ours = { number: 7, head: { ref: "console/change-1", repo: { full_name: "hostilecity/op-works" } }, base: { ref: "main" }, state: "open", merged: false, html_url: "https://github.com/hostilecity/op-works/pull/7" }
    stub_request(:post, "#{api}/pulls").to_return(status: 422, body: { message: "Validation Failed" }.to_json)
    list = stub_request(:get, "#{api}/pulls?state=open&base=main&head=hostilecity:console/change-1")
    list.to_return(status: 200, body: [ ours.deep_merge(head: { repo: { full_name: "someone/op-works" } }, number: 6), ours ].to_json)
    stub_request(:get, "#{api}/pulls/7").to_return(status: 200, body: ours.to_json)
    rename = stub_request(:patch, "#{api}/pulls/7").with(body: { title: "t", body: "b" }.to_json).to_return(status: 200, body: "{}")
    expect(client.open_pull(branch: "console/change-1", title: "t", body: "b")).to eq(number: 7, url: "https://github.com/hostilecity/op-works/pull/7")
    expect(rename).to have_been_requested
    list.to_return(status: 200, body: "[]")
    expect { client.open_pull(branch: "console/change-1", title: "t", body: "b") }.to raise_error(Runs::Failure, "GitHub wouldn't open the pull request (HTTP 422: Validation Failed)")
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

  it "reads only the required workflows, by their files, on the change's own pull request, through Actions, not Checks" do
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
    stub.([ run.("completed", "success") ])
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
      stub.([ run.("completed", conclusion) ])
      expect(checks.()).to eq([ :failed, [ "Infra CI" ] ])
    end
    stub.([ run.("completed", "failure") ], console: [ run.("in_progress") ])
    expect(checks.()).to eq([ :failed, [ "Infra CI" ] ]) # a failure first, whatever still runs
    stub.([ run.("completed", "failure") ], console: [ run.("completed", "cancelled") ])
    expect(checks.()).to eq([ :failed, [ "Infra CI", "Console CI" ] ])
    stub.([ run.("completed", "cancelled") ])
    expect(checks.()).to eq([ :failed, [ "Infra CI" ], :cancelled ])
    stub.([ run.("completed", "success") ], total: 101) # more than one page: nothing is assumed (R99-4)
    expect { checks.() }.to raise_error(Runs::Failure, "GitHub has more runs of Infra CI on bbbbbbb than one page: nothing was merged")
    stub.([], 404)
    expect { checks.() }.to raise_error(Runs::Failure, "GitHub wouldn't read the checks on bbbbbbb (HTTP 404)")
  end

  it "goes by each workflow's newest run alone, in whatever order GitHub lists them" do
    run = ->(number, status, conclusion = nil, **over) { { run_number: number, run_attempt: 1, status:, conclusion:, **over } }
    state = lambda do |*runs|
      [ runs, runs.reverse ].map do |listed|
        stub_ci(ci_passed, workflows: { "infra-ci.yml" => [ listed ] })
        client.check_states("b" * 40, branch: "console/change-1")
      end.uniq.sole.fetch("Infra CI")
    end
    failed, passed = run.(9, "completed", "failure"), run.(10, "completed", "success")

    expect(state.(failed, passed)).to eq(:passed)
    expect(state.(run.(9, "completed", "cancelled"), passed)).to eq(:passed)
    expect(state.(run.(9, "in_progress"), passed)).to eq(:passed)
    expect(state.(failed, run.(10, "in_progress"))).to eq(:pending)
    expect(state.(run.(9, "completed", "success"), run.(10, "queued"))).to eq(:pending)
    expect(state.(run.(9, "completed", "success"), run.(10, "completed", "failure"))).to eq(:failed)
    expect(state.(failed, run.(10, "completed", "cancelled"))).to eq(:cancelled)
    # A re-run keeps its run's number, and GitHub lists it once, as it is now.
    expect(state.(run.(9, "completed", "success", run_attempt: 2))).to eq(:passed)
    expect(state.(failed, run.(9, "in_progress", run_attempt: 2))).to eq(:pending)
    # A newer run that isn't the change's own neither passes nor blocks it.
    [ { head_branch: "other" }, { event: "push" }, { head_sha: "c" * 40 }, { head_repository: { full_name: "someone/op-works" } } ].each do |over|
      expect(state.(failed, passed.merge(over))).to eq(:failed)
      expect(state.(run.(9, "completed", "success"), run.(10, "completed", "failure", **over))).to eq(:passed)
    end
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
