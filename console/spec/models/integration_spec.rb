require "rails_helper"

# One provider's connection (P1-INTEGRATIONS, FR-S.5).
RSpec.describe Integration do
  let(:operator) { create(:operator) }
  let(:token) { "github_pat_#{'a' * 30}" }

  def github = described_class.for("github")

  def save_github(settings: { repository: "hostilecity/op-works" }, secret: token, actor: operator)
    github.change!(settings:, secret:, actor:)
  end

  it "lists every provider in catalog order, saved or not" do
    save_github
    expect(described_class.all_providers.map { [ _1.provider, _1.persisted? ] })
      .to eq([ [ "vsphere", false ], [ "vsphere_network", false ], [ "github_app", false ], [ "github", true ], [ "cloudflare", false ], [ "state_bucket", false ], [ "fleet_cmdb", false ], [ "opnsense", false ], [ "vm_access", false ], [ "backup_bucket", false ] ])
    expect { described_class.for("aws") }.to raise_error(KeyError)
  end

  it "saves settings and seals the credential, auditing the secret by name only" do
    freeze_time do
      expect(save_github).to be(true)
      saved = github
      expect(saved).to have_attributes(settings: { "repository" => "hostilecity/op-works" }, credential_set_at: Time.current, credential_expires_at: nil)
      expect(saved.credential_box).not_to include(token)
      expect(saved.credential).to eq(token)
      event = AuditEvent.sole
      expect(event).to have_attributes(action: "integration.changed", target_label: "GitHub token", secrets_changed: [ "token" ],
                                       changeset: { "repository" => [ nil, "hostilecity/op-works" ] })
      expect(event.attributes.to_json).not_to include(token)
    end
  end

  it "keeps the saved credential when the field is left blank, and records a settings change alone" do
    save_github
    box = github.credential_box
    expect(save_github(settings: { repository: "hostilecity/other" }, secret: "")).to be(true)
    expect(github.credential_box).to eq(box)
    expect(AuditEvent.order(:id).last).to have_attributes(secrets_changed: [], changeset: { "repository" => %w[hostilecity/op-works hostilecity/other] })
    expect(save_github(settings: { repository: "hostilecity/other" }, secret: "")).to be(false) # nothing changed: no entry
    expect(AuditEvent.count).to eq(2)
  end

  it "forgets a learnt expiry when the credential is replaced" do
    save_github
    github.update!(credential_expires_at: 3.days.from_now)
    save_github(secret: "github_pat_#{'b' * 30}")
    expect(github.credential_expires_at).to be_nil
  end

  it "refuses what an operator typed, saving nothing" do
    expect { save_github(settings: { repository: "not a repo", extra: "x" }, secret: "short") }.to raise_error(Integrations::Invalid) { |error|
      expect(error.errors).to eq("extra" => "is not a setting of GitHub token", "repository" => "must be owner/name", "token" => "must be at least 8 characters, with no spaces")
    }
    expect { save_github(secret: "") }.to raise_error(Integrations::Invalid, /token can't be blank: there is no saved fine-grained token/)
    expect(described_class.count + AuditEvent.count).to eq(0)
  end

  describe "status" do
    let(:run) { Run.create!(job_type: "integration_check", parameters: { "integration" => "github" }, **Run.starter_columns(operator)) }

    it "follows setup, checking, results, a credential changed since its test, and an expiry close by" do
      expect(github.status).to eq(:not_set_up)
      save_github
      integration = github
      expect(integration.status).to eq(:untested)
      integration.update!(last_check_run: run)
      expect(integration.status).to eq(:checking)
      run.update_columns(state: "succeeded", finished_at: Time.current)
      travel 1.minute
      stale = Run.create!(job_type: "integration_check", parameters: { "integration" => "github" }, **Run.starter_columns(operator))
      expect(integration.record_check!(run: stale, results: [ { "ok" => true, "text" => "old" } ])).to be(false) # not the latest test
      integration.record_check!(run:, results: [ { "ok" => true, "text" => "Reads it" } ], expires_at: 1.year.from_now)
      expect(integration.reload).to have_attributes(status: :passed, last_check_state: "passed", last_success_at: Time.current, credential_expires_at: 1.year.from_now)
      integration.update!(credential_expires_at: 3.days.from_now)
      expect(integration.status).to eq(:expiring)
      expect(integration.record_check!(run:, results: [ { "ok" => true, "text" => "a" }, { "ok" => false, "text" => "b" } ])).to be(true)
      expect(integration.reload).to have_attributes(status: :failed, last_success_at: Time.current)
      integration.record_check!(run:, results: []) # no checks ran: not a pass
      expect(integration.reload.status).to eq(:failed)
      travel 1.minute
      save_github(secret: "github_pat_#{'c' * 30}")
      expect(github.status).to eq(:untested)
    end

    it "asks for rotation after 180 days" do
      save_github
      expect(github.rotate?).to be(false)
      travel 181.days
      expect(github.rotate?).to be(true)
    end
  end

  it "is set up with a field saved under its former name: the state bucket's prefix before TENANT-CREATE (#246)" do
    key = { type: "service_account", private_key: "k", client_email: "state@example.iam.gserviceaccount.com" }.to_json
    described_class.for("state_bucket").change!(settings: { bucket: "tf-state-example", prefixes: "projects/" }, secret: key, actor: operator)
    integration = described_class.for("state_bucket")
    integration.update_columns(settings: { "bucket" => "tf-state-example", "prefix" => "projects/" })
    expect(integration.reload.status).to eq(:untested)
    expect(Integrations::Checks::StateBucket.prefixes(integration.settings)).to eq([ "projects/" ])
    integration.update_columns(settings: { "bucket" => "tf-state-example" })
    expect(integration.reload.status).to eq(:not_set_up)
  end

  it "is unique per provider, and the database refuses an unknown provider or a credential without its time" do
    save_github
    expect(described_class.new(provider: "github")).not_to be_valid
    expect { described_class.new(provider: "aws").save!(validate: false) }.to raise_error(ActiveRecord::StatementInvalid, /integrations_provider_known/)
    expect { github.update_columns(credential_set_at: nil) }.to raise_error(ActiveRecord::StatementInvalid, /integrations_credential_has_time/)
  end

  it "lets the database hold every provider in the catalog, and nothing else (ACCESS-PROVIDER)" do
    Integrations::Catalog.keys.each { |key| expect { described_class.new(provider: key).save!(validate: false) }.not_to raise_error, key }
    expect { described_class.new(provider: "aws").save!(validate: false) }.to raise_error(ActiveRecord::CheckViolation)
  end
end
