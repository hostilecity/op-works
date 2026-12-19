require "rails_helper"
require Rails.root.join("db/migrate/20261219020000_remove_github_token_integration.rb").to_s

# GITHUB-APP-REPLACES-TOKEN: the fine-grained token integration goes, its row and sealed token with it, and the provider
# is no longer allowed. Its runs stay.
RSpec.describe RemoveGithubTokenIntegration do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
  end

  it "deletes the token's integration, keeping its runs and every other integration, and refuses the provider after" do
    migration.migrate(:down)
    connection.execute("INSERT INTO integrations (provider, settings, created_at, updated_at) VALUES ('github', '{}', now(), now()), ('cloudflare', '{}', now(), now())")
    run = Run.create!(job_type: "integration_check", parameters: { "integration" => "github" }, **Run.starter_columns(Audit::SYSTEM))
    migration.migrate(:up)
    expect(connection.select_values("SELECT provider FROM integrations")).to eq([ "cloudflare" ])
    expect(run.reload).to be_persisted
    expect { connection.execute("INSERT INTO integrations (provider, settings, created_at, updated_at) VALUES ('github', '{}', now(), now())") }
      .to raise_error(ActiveRecord::StatementInvalid, /integrations_provider_known/)
  end
end
