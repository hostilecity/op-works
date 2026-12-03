require "rails_helper"

# Audit.record (FR-S.4): the one way to write the log.
RSpec.describe Audit do
  let!(:operator) { create(:operator) }

  def record(**options) = AuditEvent.transaction { described_class.record(actor: operator, action: Audit::Actions::OPERATOR_SIGNED_IN, **options) }

  it "records the actor, action, target and its name, changes, and the request id" do
    Current.request_id = "req-123"
    event = record(target: operator, changes: { "name" => [ "Old", "New" ] })
    expect(event).to have_attributes(actor_type: "operator", actor_id: operator.id, action: "operator.signed_in", target_type: "Operator",
                                     target_id: operator.id, target_label: operator.email, changeset: { "name" => %w[Old New] }, request_id: "req-123")
  ensure
    Current.reset
  end

  it "records the system as an actor with no id" do
    event = AuditEvent.transaction { described_class.record(actor: Audit::SYSTEM, action: Audit::Actions::OPERATOR_ALLOWED, target_label: "x@example.com") }
    expect(event).to have_attributes(actor_type: "system", actor_id: nil, actor_label: "system", target_type: nil, target_label: "x@example.com")
  end

  it "keeps who the actor was then, after their email changes (R70-8)" do
    event = record
    operator.update!(email: "renamed@example.com")
    expect(event.reload.actor_label).to eq(operator.email_previously_was)
  end

  it "times each event when it is written, not when its transaction began (R70-7)" do
    first, second = AuditEvent.transaction do
      a = described_class.record(actor: operator, action: Audit::Actions::OPERATOR_SIGNED_IN)
      sleep 0.01
      [ a, described_class.record(actor: operator, action: Audit::Actions::OPERATOR_SIGNED_IN) ]
    end
    expect(second.reload.occurred_at).to be > first.reload.occurred_at
  end

  it "records secrets by name only, never their values (acceptance)" do
    event = record(changes: { "url" => [ "https://esxi.lan", "https://esxi.lan:443" ] }, secrets: [ "api_token", :api_token, "password" ])
    expect(event.changeset).to eq("url" => [ "https://esxi.lan", "https://esxi.lan:443" ])
    expect(event.secrets_changed).to eq(%w[api_token password])
  end

  it "refuses a changeset key that looks like a secret outside production, and filters it in production" do
    [ "api_token", "apiKey", "client-secret", "password", "private_key", "authorization", "recovery_code", "recovery_codes", "code", "codes",
      "key", "seed", "pin", "passphrase", "totp_secret", "sessionCookie", { "nested" => { "access_key" => 1 } } ].each do |key|
      changes = key.is_a?(Hash) ? key : { key => [ nil, "hunter2" ] }
      expect { record(changes:) }.to raise_error(Audit::SecretInChangeset), key.inspect
    end

    allow(Rails.env).to receive(:production?).and_return(true)
    event = record(changes: { "list" => [ { "token" => "hunter2" } ], "recovery_codes" => %w[ABCDE-FGHIJ], "codes_issued" => 10 })
    expect(event.changeset).to eq("list" => [ { "token" => "[FILTERED]" } ], "recovery_codes" => "[FILTERED]", "codes_issued" => 10)
    expect(event.attributes.to_json).not_to include("hunter2", "ABCDE-FGHIJ")
  end

  it "lets through keys that only look like secrets, and counts of secret things (R70-3)" do
    changes = { "image_digest" => [ "sha256:a", "sha256:b" ], "hotplug" => true, "rootpath" => "/", "codes_issued" => 10, "codes_left" => 9,
                "valid_until" => "x", "monkey" => 1 }
    expect(record(changes:).changeset).to eq(changes.as_json)
  end

  it "refuses outside a transaction, an unknown action, and an actor that is not an operator or the system" do
    # Every example runs in the test's own transaction, so outside one is what the connection reports.
    allow(AuditEvent.connection).to receive(:transaction_open?).and_return(false)
    expect { described_class.record(actor: operator, action: Audit::Actions::OPERATOR_SIGNED_IN) }.to raise_error(Audit::NotInTransaction)
    allow(AuditEvent.connection).to receive(:transaction_open?).and_call_original
    expect { record(action: "operator.flew") }.to raise_error(Audit::UnknownAction)
    expect { AuditEvent.transaction { described_class.record(actor: "root", action: Audit::Actions::OPERATOR_SIGNED_IN) } }.to raise_error(ArgumentError)
    expect { AuditEvent.transaction { described_class.record(actor: Operator.new, action: Audit::Actions::OPERATOR_SIGNED_IN) } }.to raise_error(ArgumentError)
  end

  it "is rolled back with the change it records, so neither commits alone" do
    expect do
      AuditEvent.transaction do
        described_class.record(actor: operator, action: Audit::Actions::OPERATOR_SIGNED_IN)
        raise ActiveRecord::Rollback
      end
    end.not_to change(AuditEvent, :count)
  end

  it "labels every action" do
    expect(Audit::Actions::LABELS.keys).to eq(Audit::Actions::ALL)
    expect(Audit::Actions.label("operator.allowed")).to eq("Operator allowed")
    expect(Audit::Actions.label("future.action")).to eq("future.action")
  end
end
