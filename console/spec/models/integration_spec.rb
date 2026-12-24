require "rails_helper"

# One provider's connection (P1-INTEGRATIONS, FR-S.5).
RSpec.describe Integration do
  let(:operator) { create(:operator) }
  let(:token) { "cf-token-#{'a' * 30}" }

  def cloudflare = described_class.for("cloudflare")

  def save_cloudflare(settings: { zones: "example.net" }, secret: token, actor: operator)
    cloudflare.change!(settings:, secret:, actor:)
  end

  it "lists every provider in catalog order, saved or not" do
    save_cloudflare
    expect(described_class.all_providers.map { [ _1.provider, _1.persisted? ] })
      .to eq([ [ "vsphere", false ], [ "vsphere_network", false ], [ "github_app", false ], [ "cloudflare", true ], [ "state_bucket", false ], [ "fleet_cmdb", false ], [ "opnsense", false ], [ "vm_access", false ], [ "backup_bucket", false ] ])
    expect { described_class.for("aws") }.to raise_error(KeyError)
  end

  it "saves settings and seals the credential, auditing the secret by name only" do
    freeze_time do
      expect(save_cloudflare).to be(true)
      saved = cloudflare
      expect(saved).to have_attributes(settings: { "zones" => [ "example.net" ] }, credential_set_at: Time.current, credential_expires_at: nil)
      expect(saved.credential_box).not_to include(token)
      expect(saved.credential).to eq(token)
      event = AuditEvent.sole
      expect(event).to have_attributes(action: "integration.changed", target_label: "Cloudflare", secrets_changed: [ "api_token" ],
                                       changeset: { "zones" => [ nil, [ "example.net" ] ] })
      expect(event.attributes.to_json).not_to include(token)
    end
  end

  it "keeps the saved credential when the field is left blank, and records a settings change alone" do
    save_cloudflare
    box = cloudflare.credential_box
    expect(save_cloudflare(settings: { zones: "example.org" }, secret: "")).to be(true)
    expect(cloudflare.credential_box).to eq(box)
    expect(AuditEvent.order(:id).last).to have_attributes(secrets_changed: [], changeset: { "zones" => [ [ "example.net" ], [ "example.org" ] ] })
    expect(save_cloudflare(settings: { zones: "example.org" }, secret: "")).to be(false) # nothing changed: no entry
    expect(AuditEvent.count).to eq(2)
  end

  it "forgets a learnt expiry when the credential is replaced" do
    save_cloudflare
    cloudflare.update!(credential_expires_at: 3.days.from_now)
    save_cloudflare(secret: "cf-token-#{'b' * 30}")
    expect(cloudflare.credential_expires_at).to be_nil
  end

  it "refuses what an operator typed, saving nothing" do
    expect { save_cloudflare(settings: { zones: "not a zone", extra: "x" }, secret: "short") }.to raise_error(Integrations::Invalid) { |error|
      expect(error.errors).to eq("extra" => "is not a setting of Cloudflare", "zones" => "a, not, zone are not domains", "api_token" => "must be at least 8 characters, with no spaces")
    }
    expect { save_cloudflare(secret: "") }.to raise_error(Integrations::Invalid, /api_token can't be blank: there is no saved api token/)
    expect(described_class.count + AuditEvent.count).to eq(0)
  end

  describe "status" do
    let(:run) { Run.create!(job_type: "integration_check", parameters: { "integration" => "cloudflare" }, **Run.starter_columns(operator)) }

    it "follows setup, checking, results, a credential changed since its test, and an expiry close by" do
      expect(cloudflare.status).to eq(:not_set_up)
      save_cloudflare
      integration = cloudflare
      expect(integration.status).to eq(:untested)
      integration.update!(last_check_run: run)
      expect(integration.status).to eq(:checking)
      run.update_columns(state: "succeeded", finished_at: Time.current)
      travel 1.minute
      stale = Run.create!(job_type: "integration_check", parameters: { "integration" => "cloudflare" }, **Run.starter_columns(operator))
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
      save_cloudflare(secret: "cf-token-#{'c' * 30}")
      expect(cloudflare.status).to eq(:untested)
    end

    it "calls a pass untested once a later test ended without a result, but keeps a failure, and what goes by the last result" do
      save_cloudflare
      check = -> { Run.create!(job_type: "integration_check", parameters: { "integration" => "cloudflare" }, **Run.starter_columns(operator)).tap { |made| cloudflare.update!(last_check_run: made) } }
      passed = check.call
      cloudflare.record_check!(run: passed, results: [ { "ok" => true, "text" => "Reads it" } ])
      passed.update_columns(state: "succeeded", finished_at: Time.current)
      expect(cloudflare).to have_attributes(status: :passed, last_result: :passed)
      travel 1.minute
      cloudflare.change!(settings: { zones: "example.org" }, secret: "", actor: operator) # its saved credential kept
      stopped = check.call
      expect(cloudflare.status).to eq(:checking)
      stopped.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
      expect(cloudflare).to have_attributes(status: :untested, last_result: :passed)
      cloudflare.update_columns(last_check_state: "failed")
      expect(cloudflare).to have_attributes(status: :failed, last_result: :failed)
    end

    it "asks for rotation after 180 days" do
      save_cloudflare
      expect(cloudflare.rotate?).to be(false)
      travel 181.days
      expect(cloudflare.rotate?).to be(true)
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
    save_cloudflare
    expect(described_class.new(provider: "cloudflare")).not_to be_valid
    expect { described_class.new(provider: "aws").save!(validate: false) }.to raise_error(ActiveRecord::StatementInvalid, /integrations_provider_known/)
    expect { cloudflare.update_columns(credential_set_at: nil) }.to raise_error(ActiveRecord::StatementInvalid, /integrations_credential_has_time/)
  end

  it "binds the GitHub App's key to its infrastructure repository: another repository needs the key typed again, and a box moved to one won't open" do
    github_app!(actor: operator)
    app = described_class.for("github_app")
    expect(app.credential).to eq(GithubAppSupport.pem)
    expect { app.change!(settings: { app_id: "1048213", repository: "example-org/other" }, secret: "", actor: operator) }
      .to raise_error(Integrations::Invalid, /private_key must be typed again: infrastructure repository changed/)
    app.update_columns(settings: { "app_id" => "1048213", "repository" => "example-org/other" })
    expect { app.reload.credential }.to raise_error(CredentialBox::Unreadable)
    app.update_columns(credential_box: CredentialBox.seal(GithubAppSupport.pem, context: "integration:github_app")) # saved before the repository was bound
    expect { app.reload.credential }.to raise_error(CredentialBox::Unreadable)
    app.change!(settings: { app_id: "1048213", repository: "example-org/other" }, secret: GithubAppSupport.pem, actor: operator) # saved again, once
    expect(app.reload.credential).to eq(GithubAppSupport.pem)
  end

  it "lets the database hold every provider in the catalog, and nothing else (ACCESS-PROVIDER)" do
    Integrations::Catalog.keys.each { |key| expect { described_class.new(provider: key).save!(validate: false) }.not_to raise_error, key }
    expect { described_class.new(provider: "aws").save!(validate: false) }.to raise_error(ActiveRecord::CheckViolation)
  end
end
