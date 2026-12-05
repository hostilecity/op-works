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

  it "reads only the required Infra CI check as passed, pending or failed: other apps' runs don't count (review R88-3)" do
    sha = "b" * 40
    stub = ->(runs, status = 200) { stub_request(:get, "#{api}/commits/#{sha}/check-runs?check_name=Infra%20CI&per_page=100").to_return(status:, body: { check_runs: runs }.to_json) }
    stub.([ { status: "completed", conclusion: "success", name: "Infra CI" }, { status: "completed", conclusion: "success", name: "Infra CI" } ])
    expect(client.checks(sha)).to eq(:passed)
    stub.([ { status: "completed", conclusion: "success", name: "Console CI" } ]) # another workflow's success is no pass
    expect(client.checks(sha)).to eq(:pending)
    stub.([ { status: "queued", name: "Infra CI" } ])
    expect(client.checks(sha)).to eq(:pending)
    stub.([ { status: "completed", conclusion: "success", name: "Infra CI" }, { status: "completed", conclusion: "cancelled", name: "Infra CI" } ])
    expect(client.checks(sha)).to eq([ :failed, [ "Infra CI" ] ])
    stub.([], 404)
    expect { client.checks(sha) }.to raise_error(Runs::Failure, "GitHub wouldn't read the checks on bbbbbbb (HTTP 404)")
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
