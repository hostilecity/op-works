# The GitHub App integration (RUNNER-REGISTRATION-SCOPE) as specs need it: a private key made once per run, saved, and a
# last test that passed and found these accounts. Generic names only: example-org and jane-doe.
module GithubAppSupport
  ACCOUNTS = {
    "example-org" => [ "Organization", %w[example-org/api example-org/infra example-org/web-app] ],
    "jane-doe" => [ "User", %w[jane-doe/dotfiles jane-doe/side-project] ]
  }.freeze

  def self.key = (@key ||= OpenSSL::PKey::RSA.new(2048))

  def self.pem = key.to_pem

  # The check's result, as Integrations::Checks::GithubApp records it.
  def self.results(accounts = ACCOUNTS)
    installations = accounts.each_with_index.to_h do |(login, (type, repositories)), index|
      [ login, { "type" => type, "id" => (5001 + index).to_s, "repositories" => repositories.join(","), "permissions" => "actions:read,administration:write,metadata:read" } ]
    end
    [ { "ok" => true, "text" => "Installed on #{accounts.keys.to_sentence}", "app" => { "slug" => "example-op-works" }, "installations" => installations } ]
  end

  def github_app!(actor: Audit::SYSTEM, accounts: ACCOUNTS, at: nil, repository: "example-org/infra")
    Integration.transaction { Integration.for("github_app").change!(settings: { app_id: "1048213", repository: }, secret: GithubAppSupport.pem, actor:) }
    Integration.for("github_app").tap do |integration|
      at ||= integration.credential_set_at
      integration.update_columns(last_check_state: "passed", last_checked_at: at, last_success_at: at, check_results: GithubAppSupport.results(accounts))
    end
  end

  # The GitHub App as the infrastructure repository's credential too (GITHUB-APP-REPLACES-TOKEN): saved for repository,
  # with GitHub stubbed to find its installation, mint a token of its own for each use's permissions, and revoke it.
  def infrastructure_app!(repository = "hostilecity/op-works", actor: Audit::SYSTEM)
    Integration.transaction { Integration.for("github_app").change!(settings: { app_id: "1048213", repository: }, secret: GithubAppSupport.pem, actor:) }
    stub_infrastructure_tokens(repository)
    Integration.for("github_app")
  end

  INFRASTRUCTURE_INSTALLATION = 7001
  # Each use's permissions, by the name its token is minted under in specs.
  INFRASTRUCTURE_USES = { "clone" => Integrations::GithubApp::CLONE, "push" => Integrations::GithubApp::PUSH,
                          "pull_read" => Integrations::GithubApp::PULL_READ, "ci" => Integrations::GithubApp::CI }.freeze

  # The token GitHub mints in specs for one use (INFRASTRUCTURE_USES): ghs_, its name and padding, 40 characters.
  def infrastructure_token(use) = "ghs_#{use.delete('_')}".ljust(40, "x")

  def stub_infrastructure_tokens(repository = "hostilecity/op-works")
    stub_request(:get, "https://api.github.com/repos/#{repository}/installation").to_return(status: 200, body: { id: INFRASTRUCTURE_INSTALLATION }.to_json)
    INFRASTRUCTURE_USES.each do |use, permissions|
      stub_request(:post, "https://api.github.com/app/installations/#{INFRASTRUCTURE_INSTALLATION}/access_tokens")
        .with(body: { permissions:, repositories: [ repository.split("/").last ] }.to_json).to_return(status: 201, body: { token: infrastructure_token(use) }.to_json)
    end
    stub_request(:delete, "https://api.github.com/installation/token").to_return(status: 204)
  end

  # The token requests for the infrastructure repository (its name) with these permissions, as GitHub got them.
  def infrastructure_token_request(name, permissions)
    a_request(:post, "https://api.github.com/app/installations/#{INFRASTRUCTURE_INSTALLATION}/access_tokens").with(body: { permissions:, repositories: [ name ] }.to_json)
  end

  # A use's token, revoked once the use was over.
  def token_revocation(use) = a_request(:delete, "https://api.github.com/installation/token").with(headers: { "Authorization" => "Bearer #{infrastructure_token(use)}" })
end

RSpec.configure { |config| config.include GithubAppSupport }
