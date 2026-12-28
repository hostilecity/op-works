require "rails_helper"

# The GitHub App integration (RUNNER-REGISTRATION-SCOPE, ADR 0003 as amended) against a stubbed GitHub: its test signs
# in as the app, lists its installations and their repositories and checks their permissions; the worker's client mints
# installation tokens narrowed to each use, and runner tokens with them; the web app reads only the last test's result.
RSpec.describe Integrations::GithubApp do
  let(:operator) { create(:operator) }
  let(:github) { "https://api.github.com" }
  let(:settings) { { "app_id" => "1048213", "repository" => "example-org/infra" } }
  let(:key) { GithubAppSupport.key }
  let(:all_permissions) { { contents: "write", pull_requests: "write", administration: "write", actions: "read", metadata: "read" } }

  def json(body, status: 200) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  # A request signed as the app: a JWT whose signature the app's public key checks, issued by its App ID.
  def jwt?(request)
    header, payload, signature = request.headers["Authorization"].delete_prefix("Bearer ").split(".")
    claims = JSON.parse(Base64.urlsafe_decode64(payload))
    key.public_key.verify(OpenSSL::Digest.new("SHA256"), Base64.urlsafe_decode64(signature), "#{header}.#{payload}") &&
      claims["iss"] == "1048213" && claims["exp"] - claims["iat"] == 600 && JSON.parse(Base64.urlsafe_decode64(header)) == { "alg" => "RS256", "typ" => "JWT" }
  end

  describe Integrations::Checks::GithubApp do
    let(:run) { Run.create!(job_type: "integration_check", parameters: { "integration" => "github_app" }, **Run.starter_columns(operator)) }
    let(:log) { RunLog.new(run, secrets: described_class.secrets(GithubAppSupport.pem, "private_key")) }

    def outcome(credential = GithubAppSupport.pem) = Integrations::Check.for(Integration.new(provider: "github_app", settings:), credential:, log:).call

    def results(found = outcome) = found.results.map { [ _1["ok"], _1["text"] ] }

    def installation(id, login, type, permissions: all_permissions) = { id:, account: { login:, type: }, permissions: }

    def app!(installations, repositories: { 11 => %w[example-org/infra example-org/web-app], 12 => %w[jane-doe/side-project] })
      stub_request(:get, "#{github}/app").with { jwt?(_1) }.to_return(json({ slug: "example-op-works" }))
      stub_request(:get, "#{github}/app/installations?per_page=100&page=1").with { jwt?(_1) }.to_return(json(installations))
      repositories.each do |id, names|
        stub_request(:post, "#{github}/app/installations/#{id}/access_tokens").with(body: { permissions: { metadata: "read" } }.to_json) { jwt?(_1) }
                                                                             .to_return(json({ token: "ghs_#{id.to_s * 18}" }, status: 201))
        stub_request(:get, "#{github}/installation/repositories?per_page=100&page=1").with(headers: { "Authorization" => "Bearer ghs_#{id.to_s * 18}" })
                                                                                .to_return(json({ repositories: names.map { { full_name: _1 } } }))
      end
      infrastructure!
    end

    # The infrastructure repository's token, narrowed to it and the worker's uses there, and Infra CI's runs read with it.
    def infrastructure!(minted: json({ token: "ghs_#{'f' * 36}" }, status: 201), runs: json({ total_count: 0, workflow_runs: [] }))
      body = { repositories: [ "infra" ], permissions: { contents: "write", pull_requests: "write", actions: "read", metadata: "read" } }
      stub_request(:post, "#{github}/app/installations/11/access_tokens").with(body: body.to_json) { jwt?(_1) }.to_return(minted)
      stub_request(:get, "#{github}/repos/example-org/infra/actions/workflows/infra-ci.yml/runs?per_page=1").with(headers: { "Authorization" => "Bearer ghs_#{'f' * 36}" }).to_return(runs)
      stub_request(:delete, "#{github}/installation/token").with(headers: { "Authorization" => "Bearer ghs_#{'f' * 36}" }).to_return(status: 204)
    end

    it "passes an app installed with its permissions, recording each installation's account, type, repositories and permissions" do
      app!([ installation(11, "example-org", "Organization", permissions: all_permissions.merge(organization_self_hosted_runners: "write", members: "read")),
             installation(12, "jane-doe", "User", permissions: all_permissions.merge(administration: "admin", nested: { x: 1 })) ])
      found = outcome
      expect(results(found)).to eq([ [ true, "Installed on example-org (2 repositories) and jane-doe (1 repository)" ], [ true, "Reads Infra CI's workflow runs on example-org/infra" ] ])
      expect(a_request(:delete, "#{github}/installation/token")).to have_been_made.once # the infrastructure repository's token, revoked once read with
      expect(found.results.first).to include("app" => { "slug" => "example-op-works" }, "installations" => {
        "example-org" => { "type" => "Organization", "id" => "11", "repositories" => "example-org/infra,example-org/web-app",
                           "permissions" => "actions:read,administration:write,contents:write,members:read,metadata:read,organization_self_hosted_runners:write,pull_requests:write" },
        "jane-doe" => { "type" => "User", "id" => "12", "repositories" => "jane-doe/side-project",
                        "permissions" => "actions:read,administration:admin,contents:write,metadata:read,pull_requests:write" }
      })
      expect(run.log_lines.pluck(:text).join("\n")).not_to include("ghs_", key.to_pem.lines[1].strip)
    end

    it "fails when GitHub won't give the infrastructure repository a token with the worker's permissions, or Infra CI's runs can't be read with it" do
      app!([ installation(11, "example-org", "Organization", permissions: all_permissions.merge(organization_self_hosted_runners: "write")) ], repositories: { 11 => %w[example-org/infra] })
      infrastructure!(minted: json({ message: "The permissions requested are not granted to this installation." }, status: 422))
      expect(results.last).to eq([ false, "GitHub wouldn't mint a token for example-org/infra with Contents and Pull requests (read/write), Actions and Metadata (read): " \
                                          "HTTP 422: The permissions requested are not granted to this installation." ])
      infrastructure!(runs: json({ message: "Not Found" }, status: 404))
      expect(results.last).to eq([ false, "Can't read Infra CI's workflow runs on example-org/infra (.github/workflows/infra-ci.yml on its default branch): HTTP 404: Not Found" ])
      infrastructure!(runs: { status: 502, body: "<html>" })
      stub_request(:delete, "#{github}/installation/token").to_raise(SocketError) # a revocation that fails changes nothing
      expect(results.last).to eq([ false, "Can't read Infra CI's workflow runs on example-org/infra (.github/workflows/infra-ci.yml on its default branch): HTTP 502" ])
      expect(run.log_lines.pluck(:text).join("\n")).not_to include("ghs_")
    end

    it "fails naming each permission an installation lacks, and an infrastructure repository it doesn't reach" do
      app!([ installation(11, "example-org", "Organization", permissions: all_permissions.merge(administration: "read")),
             installation(12, "jane-doe", "User", permissions: all_permissions.except(:actions)) ],
           repositories: { 11 => %w[example-org/web-app], 12 => %w[jane-doe/side-project] })
      expect(results).to eq([ [ true, "Installed on example-org (1 repository) and jane-doe (1 repository)" ],
                              [ false, "Missing Administration (read/write) on example-org" ], [ false, "Missing Self-hosted runners (read/write) on example-org" ],
                              [ false, "Missing Actions (read) on jane-doe" ], [ false, "Not installed on example-org/infra" ] ])
    end

    it "stops on a key it can't read, an app GitHub refuses, no installation, a listing it can't finish or a token GitHub won't mint" do
      expect(results(outcome("-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----\n")))
        .to eq([ [ false, "The private key can't be read: save the .pem file from the app's settings" ] ])
      stub_request(:get, "#{github}/app").to_return(json({ message: "A JSON web token could not be decoded" }, status: 401))
      expect(results).to eq([ [ false, "GitHub refused the app: check its App ID and private key (HTTP 401: A JSON web token could not be decoded)" ] ])
      app!([])
      expect(results).to eq([ [ false, "The app isn't installed on any account: install it from its page on GitHub" ] ])
      stub_request(:get, "#{github}/app/installations?per_page=100&page=1").to_return(json({ message: "Server Error" }, status: 500))
      expect(results).to eq([ [ false, "Couldn't list app installations: HTTP 500: Server Error" ] ])
      stub_const("Integrations::GithubApp::PAGES", 1)
      stub_const("#{described_class}::PAGES", 1)
      stub_request(:get, "#{github}/app/installations?per_page=100&page=1").to_return(json((1..100).map { installation(_1, "a#{_1}", "User") }))
      expect(results).to eq([ [ false, "Couldn't list every one of app installations (over 100)" ] ])
      app!([ installation(11, "example-org", "Organization") ])
      stub_request(:post, "#{github}/app/installations/11/access_tokens").to_return(json({ message: "Not Found" }, status: 404))
      expect(results).to eq([ [ false, "GitHub wouldn't mint an installation token: HTTP 404: Not Found" ] ])
    end

    it "masks each line of the key" do
      masked = described_class.secrets(GithubAppSupport.pem, "private_key")["private_key"]
      expect(masked.lines.size).to eq(GithubAppSupport.pem.lines.size - 2)
      expect(masked).not_to include("-----")
    end
  end

  describe "the last passing test, as the web app reads it" do
    it "lists the accounts and repositories only while the last test passed after the key now saved" do
      expect(described_class.ready?).to be(false)
      expect(described_class.accounts).to eq([])
      integration = github_app!(actor: operator)
      expect(described_class.ready?).to be(true)
      expect(described_class.accounts.map { [ _1.login, _1.org?, _1.repositories ] }).to eq([ [ "example-org", true, %w[example-org/api example-org/infra example-org/web-app] ],
                                                                                               [ "jane-doe", false, %w[jane-doe/dotfiles jane-doe/side-project] ] ])
      expect(described_class.account("Example-Org").login).to eq("example-org")
      integration.update_columns(last_checked_at: integration.credential_set_at - 1.minute)
      expect(described_class.accounts).to eq([])
      integration.update_columns(last_checked_at: Time.current, check_results: [ { "ok" => false, "text" => "x" } ])
      expect(described_class.accounts).to eq([])
    end

    it "refuses a target the last test didn't find" do
      expect(described_class.target_refusal(RunnerTarget.parse("org:example-org"))).to eq("Set up the GitHub integration in Settings, Integrations first.")
      github_app!(actor: operator)
      {
        "org:example-org" => nil, "repo:example-org/web-app" => nil, "repo:jane-doe/side-project" => nil,
        "org:jane-doe" => "jane-doe is a user account: register its runners to one repository.",
        "org:other" => "The GitHub App isn't installed on other: install it there on GitHub, then refresh the list.",
        "repo:jane-doe/secret" => "The GitHub App can't see jane-doe/secret: give it access on GitHub, then refresh the list."
      }.each { |target, said| expect(described_class.target_refusal(RunnerTarget.parse(target))).to eq(said), target }
    end

    it "compares GitHub's permission levels" do
      expect([ %w[write read], %w[admin write], %w[read write], [ nil, "read" ], %w[odd read] ].map { described_class.grants?(*_1) }).to eq([ true, true, false, false, false ])
    end
  end

  describe "the worker's client" do
    let(:minted) { [] }
    let(:client) { described_class.new(settings:, key: GithubAppSupport.pem, on_token: ->(token) { minted << token }) }

    def installation!(path, id: 77) = stub_request(:get, "#{github}#{path}/installation").with { jwt?(_1) }.to_return(json({ id: }))

    def token!(body, token: "ghs_installation000000000000", id: 77)
      stub_request(:post, "#{github}/app/installations/#{id}/access_tokens").with(body: body.to_json) { jwt?(_1) }.to_return(json({ token: }, status: 201))
    end

    it "mints a repository runner's tokens with a token narrowed to Administration on that repository" do
      installation!("/repos/jane-doe/side-project")
      token!({ permissions: { administration: "write" }, repositories: [ "side-project" ] })
      stub_request(:post, "#{github}/repos/jane-doe/side-project/actions/runners/registration-token").with(headers: { "Authorization" => "Bearer ghs_installation000000000000" })
                                                                                               .to_return(json({ token: "AREGISTRATION0001" }, status: 201))
      stub_request(:post, "#{github}/repos/jane-doe/side-project/actions/runners/remove-token").to_return(json({ token: "AREMOVAL0001" }, status: 201))
      target = RunnerTarget.parse("repo:jane-doe/side-project")
      expect(client.runner_token(target, :registration)).to eq("AREGISTRATION0001")
      expect(client.runner_token(target, :remove)).to eq("AREMOVAL0001")
      expect(minted).to eq([ "ghs_installation000000000000", "AREGISTRATION0001", "ghs_installation000000000000", "AREMOVAL0001" ])
    end

    it "mints an organization runner's token with Self-hosted runners alone, and deletes the runners left by name" do
      installation!("/orgs/example-org")
      token!({ permissions: { organization_self_hosted_runners: "write" } })
      stub_request(:post, "#{github}/orgs/example-org/actions/runners/registration-token").to_return(json({ token: "AORG0001" }, status: 201))
      target = RunnerTarget.parse("org:example-org")
      expect(client.runner_token(target, :registration)).to eq("AORG0001")
      stub_request(:get, "#{github}/orgs/example-org/actions/runners?per_page=100&page=1")
        .to_return(json({ runners: [ { id: 1, name: "runner-1" }, { id: 2, name: "other-1" }, { id: 3, name: "runner-3" }, "x" ] }))
      gone = [ stub_request(:delete, "#{github}/orgs/example-org/actions/runners/1").to_return(status: 204), stub_request(:delete, "#{github}/orgs/example-org/actions/runners/3").to_return(status: 404) ]
      expect(client.delete_runners(target, %w[runner-1 runner-2 runner-3])).to eq(%w[runner-1 runner-3])
      gone.each { expect(_1).to have_been_requested.once }
      expect(a_request(:delete, "#{github}/orgs/example-org/actions/runners/2")).not_to have_been_made
    end

    it "mints the infrastructure repository's tokens narrowed to it and each use's permissions (GITHUB-APP-REPLACES-TOKEN)" do
      installation!("/repos/example-org/infra")
      token!({ permissions: { contents: "read" }, repositories: [ "infra" ] }, token: "ghs_clone00000000000000")
      token!({ permissions: { contents: "write", pull_requests: "write" }, repositories: [ "infra" ] }, token: "ghs_push000000000000000")
      token!({ permissions: { actions: "read", metadata: "read" }, repositories: [ "infra" ] }, token: "ghs_ci00000000000000000")
      found = [ described_class::CLONE, described_class::PUSH, described_class::CI ].map { client.repository_token("example-org/infra", _1) }
      expect(found).to eq(%w[ghs_clone00000000000000 ghs_push000000000000000 ghs_ci00000000000000000])
      expect(minted).to eq(found)
      expect(described_class.repository).to eq("")
      expect(github_app!(actor: operator).then { described_class.repository(_1) }).to eq("example-org/infra")
    end

    it "follows the runners' pages, and reads jobs of the one repository or the organization's repositories" do
      installation!("/orgs/example-org")
      token!({ permissions: { organization_self_hosted_runners: "write" } })
      stub_request(:get, "#{github}/orgs/example-org/actions/runners?per_page=100&page=1").to_return(json({ runners: (1..100).map { { id: _1, name: "x-#{_1}" } } }))
      stub_request(:get, "#{github}/orgs/example-org/actions/runners?per_page=100&page=2").to_return(json({ runners: [ { id: 101, name: "runner-1" } ] }))
      stub_request(:delete, "#{github}/orgs/example-org/actions/runners/101").to_return(status: 204)
      expect(client.delete_runners(RunnerTarget.parse("org:example-org"), %w[runner-1])).to eq(%w[runner-1])

      token!({ permissions: { actions: "read", metadata: "read" } }, token: "ghs_read000000000000000")
      stub_request(:get, "#{github}/installation/repositories?per_page=100&page=1").to_return(json({ repositories: (1..100).map { { full_name: "example-org/r#{_1}" } } }))
      stub_request(:get, "#{github}/installation/repositories?per_page=100&page=2").to_return(json({ repositories: [ { full_name: "jane-doe/x" }, { full_name: "Example-Org/last" } ] }))
      repositories, token = client.jobs_access(RunnerTarget.parse("org:example-org"))
      expect([ repositories.size, repositories.last, token ]).to eq([ 101, "Example-Org/last", "ghs_read000000000000000" ])
      installation!("/repos/jane-doe/side-project")
      token!({ permissions: { actions: "read", metadata: "read" }, repositories: [ "side-project" ] }, token: "ghs_read111111111111111")
      expect(client.jobs_access(RunnerTarget.parse("repo:jane-doe/side-project"))).to eq([ [ "jane-doe/side-project" ], "ghs_read111111111111111" ])
    end

    it "fails with GitHub's own words, never a token, and refuses a key it can't read" do
      target = RunnerTarget.parse("org:example-org")
      stub_request(:get, "#{github}/orgs/example-org/installation").to_return(json({ message: "Not Found" }, status: 404))
      expect { client.runner_token(target, :registration) }.to raise_error(Runs::Failure, "GitHub wouldn't find the GitHub App's installation on example-org (HTTP 404: Not Found)")
      installation!("/orgs/example-org")
      stub_request(:post, "#{github}/app/installations/77/access_tokens").to_return(status: 422, body: "not json")
      expect { client.runner_token(target, :registration) }.to raise_error(Runs::Failure, "GitHub wouldn't mint an installation token for example-org (HTTP 422)")
      token!({ permissions: { organization_self_hosted_runners: "write" } })
      stub_request(:post, "#{github}/orgs/example-org/actions/runners/remove-token").to_return(json({ message: "Resource not accessible by integration" }, status: 403))
      expect { client.runner_token(target, :remove) }.to raise_error(Runs::Failure, "GitHub wouldn't mint a removal token for example-org (HTTP 403: Resource not accessible by integration)")
      stub_request(:get, "#{github}/orgs/example-org/actions/runners?per_page=100&page=1").to_return(json({ message: "Forbidden" }, status: 403))
      expect { client.delete_runners(target, %w[runner-1]) }.to raise_error(Runs::Failure, "GitHub wouldn't list example-org's runners (HTTP 403: Forbidden)")
      stub_request(:get, "#{github}/orgs/example-org/actions/runners?per_page=100&page=1").to_return(json({ runners: [ { id: 1, name: "runner-1" } ] }))
      stub_request(:delete, "#{github}/orgs/example-org/actions/runners/1").to_return(json({ message: "Busy" }, status: 422))
      expect(client.delete_runners(target, %w[runner-1])).to eq([]) # running a job: left, GitHub won't delete it
      stub_request(:delete, "#{github}/orgs/example-org/actions/runners/1").to_return(json({ message: "Server Error" }, status: 500))
      expect { client.delete_runners(target, %w[runner-1]) }.to raise_error(Runs::Failure, "GitHub wouldn't delete runner runner-1 from example-org (HTTP 500: Server Error)")
      token!({ permissions: { actions: "read", metadata: "read" } })
      stub_request(:get, "#{github}/installation/repositories?per_page=100&page=1").to_return(json({ message: "Bad credentials" }, status: 401))
      expect { client.jobs_access(target) }.to raise_error(Runs::Failure, "GitHub wouldn't list the installation's repositories (HTTP 401: Bad credentials)")
      stub_request(:get, "#{github}/orgs/example-org/installation").to_raise(SocketError)
      expect { client.runner_token(target, :registration) }.to raise_error(Runs::Failure, /\AGitHub: couldn't reach api.github.com/)
      expect { described_class.new(settings:, key: "not a key") }.to raise_error(Runs::Failure, "the GitHub App's private key can't be read: save it again in Settings, Integrations")
      expect(described_class.new(settings:, key: GithubAppSupport.pem)).to be_a(described_class) # on_token defaults to nothing
    end
  end
end
