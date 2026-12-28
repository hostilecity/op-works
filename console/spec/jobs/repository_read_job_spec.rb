require "rails_helper"

# The GitHub App's repositories read, read-only, for the runner's dialog (RUNNER-REGISTRATION-SCOPE).
RSpec.describe Runs::RepositoryReadJob do
  let(:operator) { create(:operator) }
  let(:api) { "https://api.github.com" }
  let(:granted) { { contents: "write", pull_requests: "write", administration: "write", actions: "read", metadata: "read", organization_self_hosted_runners: "write" } }

  def read = Runs.read_repositories!(actor: operator).tap { described_class.perform_now(_1.id) }.reload

  def accounts = Integrations::GithubApp.accounts.map { [ _1.login, _1.repositories.size, _1.id ] }

  def listed(path, *pages) = pages.each_with_index { |body, at| stub_request(:get, "#{api}#{path}?per_page=100&page=#{at + 1}").to_return(status: 200, body: body.to_json) }

  def installed(id, login, type, permissions: granted, **) = { id:, account: { login:, type: }, permissions:, ** }

  def token!(id, value)
    stub_request(:post, "#{api}/app/installations/#{id}/access_tokens").with(body: { permissions: { metadata: "read" } }.to_json).to_return(status: 201, body: { token: value }.to_json)
  end

  # Each account's repositories, by its own token, over as many pages as they take.
  def repositories!(token, *names)
    names.each_slice(100).with_index(1).to_a.then { _1.empty? ? [ [ [], 1 ] ] : _1 }.each do |slice, page|
      stub_request(:get, "#{api}/installation/repositories?per_page=100&page=#{page}").with(headers: { "Authorization" => "Bearer #{token}" }).to_return(status: 200, body: { repositories: slice.map { { full_name: _1 } } }.to_json)
    end
  end

  before { stub_request(:delete, "#{api}/installation/token").to_return(status: 204) }

  it "keeps each account's repositories, every page of them, without touching what the test found of the app" do
    github_app!(actor: operator, at: 1.hour.ago)
    Integration.for("github_app").update_columns(credential_set_at: 2.hours.ago)
    listed("/app/installations", [ installed(11, "example-org", "Organization"), installed(12, "jane-doe", "User", permissions: granted.except(:organization_self_hosted_runners)),
                                   installed(13, "paused-org", "Organization", suspended_at: "2026-12-01T00:00:00Z"), installed(14, "small-org", "Organization", permissions: granted.except(:administration)) ])
    { 11 => "a", 12 => "b", 14 => "c" }.each { |id, letter| token!(id, "ghs_#{letter * 36}") }
    repositories!("ghs_#{'a' * 36}")
    repositories!("ghs_#{'b' * 36}", *(1..120).map { "jane-doe/game-#{_1}" })
    repositories!("ghs_#{'c' * 36}", "small-org/app")
    tested = Integration.for("github_app").last_checked_at
    run = read
    expect(run).to have_attributes(state: "succeeded", summary: "Read 120 repositories on example-org and jane-doe.")
    expect(run.log_lines.map(&:text)).to include("Left out small-org: the app has no Administration there.")
    expect(Integrations::GithubApp.target_refusal(RunnerTarget.parse("org:small-org"))).to eq("The GitHub App has no Administration on small-org: grant it on GitHub, then refresh the list.")
    expect(run.log_lines.map(&:text).join).not_to include("ghs_")
    expect(accounts).to eq([ [ "example-org", 0, "11" ], [ "jane-doe", 120, "12" ] ])
    expect(Integration.for("github_app")).to have_attributes(last_checked_at: tested, last_check_state: "passed", check_results: [ include("text" => "Installed on example-org and jane-doe", "app" => { "slug" => "example-op-works" }) ])
    expect(Integrations::GithubApp.read_at).to be_within(5.seconds).of(Time.current)
    expect(a_request(:delete, "#{api}/installation/token")).to have_been_made.times(3)
  end

  it "keeps the list it had when GitHub refuses, when no account is left, and when the app isn't tested any more" do
    expect(read.log_lines.last.text).to eq("Failed: GitHub isn't set up in Settings, Integrations")
    github_app!(actor: operator)
    before = accounts
    stub_request(:get, "#{api}/app/installations?per_page=100&page=1").to_return(status: 401, body: { message: "Bad credentials" }.to_json)
    expect(read.log_lines.last.text).to eq("Failed: GitHub wouldn't list the app's installations (HTTP 401: Bad credentials)")
    listed("/app/installations", [])
    expect(read.log_lines.last.text).to eq("Failed: The app isn't installed on any account that lets it register runners")
    expect(accounts).to eq(before)
    listed("/app/installations", [ installed(12, "jane-doe", "User") ])
    token!(12, "ghs_#{'b' * 36}")
    stub_request(:get, "#{api}/installation/repositories?per_page=100&page=1").to_return(status: 500, body: "{}")
    expect(read.log_lines.last.text).to eq("Failed: GitHub wouldn't list the installation's repositories (HTTP 500)")
    expect(a_request(:delete, "#{api}/installation/token")).to have_been_made.once # revoked all the same
    repositories!("ghs_#{'b' * 36}", "jane-doe/new")
    Integration.for("github_app").update_columns(last_check_state: "failed")
    expect(read.log_lines.last.text).to eq("Failed: GitHub has to be tested in Settings, Integrations first")
  end
end
