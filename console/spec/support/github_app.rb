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

  def github_app!(actor: Audit::SYSTEM, accounts: ACCOUNTS, at: nil)
    Integration.transaction { Integration.for("github_app").change!(settings: { app_id: "1048213", repository: "example-org/infra" }, secret: GithubAppSupport.pem, actor:) }
    Integration.for("github_app").tap do |integration|
      at ||= integration.credential_set_at
      integration.update_columns(last_check_state: "passed", last_checked_at: at, last_success_at: at, check_results: GithubAppSupport.results(accounts))
    end
  end
end

RSpec.configure { |config| config.include GithubAppSupport }
