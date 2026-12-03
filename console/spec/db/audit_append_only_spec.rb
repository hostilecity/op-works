require "rails_helper"

# P1-AUDIT acceptance: the database refuses update and delete on audit rows, against the real PostgreSQL (FR-S.4).
# Each attempt runs in a savepoint so the refusal does not abort the example's transaction.
RSpec.describe "audit_events is append-only in the database" do
  let(:connection) { ApplicationRecord.connection }
  let!(:event) { AuditEvent.transaction { Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::OPERATOR_ALLOWED, target_label: "a@example.com", changes: { "email" => [ nil, "a@example.com" ] }) } }

  def attempt(sql) = AuditEvent.transaction(requires_new: true) { connection.execute(sql) }

  def refused(sql, operation)
    expect { attempt(sql) }.to raise_error(ActiveRecord::StatementInvalid, /audit_events is append-only: #{operation} is not allowed/), sql
  end

  it "refuses UPDATE of any column, even as raw SQL" do
    refused("UPDATE audit_events SET action = 'operator.disallowed' WHERE id = #{event.id}", "UPDATE")
    refused("UPDATE audit_events SET changeset = '{}' WHERE id = #{event.id}", "UPDATE")
    refused("UPDATE audit_events SET occurred_at = now() - interval '1 year'", "UPDATE")
    expect(AuditEvent.find(event.id)).to have_attributes(action: "operator.allowed", changeset: { "email" => [ nil, "a@example.com" ] })
  end

  it "refuses DELETE and TRUNCATE" do
    refused("DELETE FROM audit_events WHERE id = #{event.id}", "DELETE")
    refused("DELETE FROM audit_events", "DELETE")
    refused("TRUNCATE audit_events", "TRUNCATE")
    expect(AuditEvent.exists?(event.id)).to be(true)
  end

  it "refuses through Active Record too, before reaching the database" do
    expect { event.update!(action: "operator.disallowed") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { event.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { event.delete }.to raise_error(ActiveRecord::ReadOnlyRecord)
    savepoint = ->(&block) { AuditEvent.transaction(requires_new: true, &block) }
    expect { savepoint.() { AuditEvent.where(id: event.id).update_all(action: "x") } }.to raise_error(ActiveRecord::StatementInvalid, /append-only/)
    expect { savepoint.() { AuditEvent.where(id: event.id).delete_all } }.to raise_error(ActiveRecord::StatementInvalid, /append-only/)
  end

  it "sets the time by the database clock and enforces the actor's shape" do
    expect(event.reload.occurred_at).to be_within(5.seconds).of(Time.current)
    expect { attempt("INSERT INTO audit_events (actor_type, actor_label, action) VALUES ('host', 'x', 'operator.signed_in')") }.to raise_error(ActiveRecord::StatementInvalid, /check constraint/)
    expect { attempt("INSERT INTO audit_events (actor_type, actor_id, actor_label, action) VALUES ('host', 1, 'x', 'operator.signed_in')") }.to raise_error(ActiveRecord::StatementInvalid, /actor_type_valid/)
    expect { attempt("INSERT INTO audit_events (actor_type, actor_id, actor_label, action) VALUES ('system', 1, 'x', 'operator.signed_in')") }.to raise_error(ActiveRecord::StatementInvalid, /actor_id_matches_type/)
    expect { attempt("INSERT INTO audit_events (actor_type, actor_label, action) VALUES ('operator', 'x', 'operator.signed_in')") }.to raise_error(ActiveRecord::StatementInvalid, /actor_id_matches_type/)
  end

  it "keeps the trigger in db/schema.rb, so every database built from it is guarded" do
    schema = Rails.root.join("db/schema.rb").read
    expect(schema).to include("create_trigger :audit_events_no_update_or_delete", "create_trigger :audit_events_no_truncate", "create_function :audit_events_append_only")
  end
end
