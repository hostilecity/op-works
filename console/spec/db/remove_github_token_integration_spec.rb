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

  def alert!(key, resolved: false)
    connection.execute("INSERT INTO alerts (key, subject, first_raised_at, resolved_at, created_at, updated_at) " \
                       "VALUES (#{connection.quote(key)}, 'x', now(), #{resolved ? "'2026-12-01'" : 'NULL'}, now(), now())")
  end

  it "deletes the token's integration, audited, resolves its open alerts, keeps runs, audit entries and every other integration, and refuses the provider after" do
    migration.migrate(:down)
    connection.execute("INSERT INTO integrations (provider, settings, credential_box, credential_set_at, created_at, updated_at) " \
                       "VALUES ('github', '{\"repository\": \"example-org/infra\"}', 'sealed', now(), now(), now()), ('cloudflare', '{}', NULL, NULL, now(), now())")
    run = Run.create!(job_type: "integration_check", parameters: { "integration" => "github" }, **Run.starter_columns(Audit::SYSTEM))
    earlier = AuditEvent.transaction { Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::INTEGRATION_CHANGED, target_label: "GitHub token", secrets: [ "token" ]) }
    %w[integration.github.failed integration.github.expiring integration.github_app.failed].each { alert!(_1) }
    alert!("integration.github.rotate", resolved: true)
    migration.migrate(:up)
    expect(connection.select_values("SELECT provider FROM integrations")).to eq([ "cloudflare" ])
    expect(run.reload).to be_persisted
    expect(earlier.reload).to be_persisted
    expect(AuditEvent.where.not(id: earlier.id).sole).to have_attributes(actor_type: "system", action: "integration.changed", target_type: "Integration", target_label: "GitHub token",
                                                                       changeset: { "repository" => [ "example-org/infra", nil ] }, secrets_changed: [ "token" ])
    open = Alert.open.pluck(:key)
    expect(open).to eq([ "integration.github_app.failed" ]) # github_app's are never the token's
    expect(Alert.find_by!(key: "integration.github.rotate").resolved_at).to eq(Time.zone.parse("2026-12-01")) # one resolved before keeps its time
    expect { connection.execute("INSERT INTO integrations (provider, settings, created_at, updated_at) VALUES ('github', '{}', now(), now())") }
      .to raise_error(ActiveRecord::StatementInvalid, /integrations_provider_known/)
  end

  it "does nothing but drop the provider when no token was ever saved, and goes back by allowing it again" do
    migration.migrate(:down)
    expect { migration.migrate(:up) }.not_to change(AuditEvent, :count)
    expect(Integration.count).to eq(0)
    migration.migrate(:down)
    expect { connection.execute("INSERT INTO integrations (provider, settings, created_at, updated_at) VALUES ('github', '{}', now(), now())") }.not_to raise_error
  end
end
