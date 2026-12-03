# The append-only audit log (P1-AUDIT, FR-S.4), as in fleet-cmdb. Rows are written only through Audit.record, and a
# trigger refuses UPDATE, DELETE and TRUNCATE (db/functions, db/triggers), so no code path can rewrite history.
#
# There are no foreign keys: an entry outlives what it names (a removed allowlist entry, a reset second factor), and a
# foreign key would stop those rows from ever being deleted.
class CreateAuditEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :audit_events do |t|
      t.string :actor_type, null: false, limit: 32
      t.bigint :actor_id
      # Who it was when it happened ("system", or the operator's email then), so the log and its Who filter read the same
      # after an operator's email changes.
      t.string :actor_label, null: false, limit: 254
      t.string :action, null: false, limit: 64
      t.string :target_type, limit: 64
      t.bigint :target_id
      # What the target was called when it happened (an email, an instance name), so the log reads the same after
      # the record is gone or renamed, and the Target filter can match it.
      t.string :target_label, limit: 254
      t.jsonb :changeset, null: false, default: {}
      # Names of secrets that changed. Never their values (FR-S.4).
      t.string :secrets_changed, array: true, null: false, default: []
      # ActionDispatch::RequestId accepts incoming X-Request-Id values up to 255 characters.
      t.string :request_id, limit: 255
      # Server clock, set by the database, never by the caller: the moment of the insert (clock_timestamp), not the
      # transaction's start, so a write after a lock wait is timed after it.
      t.datetime :occurred_at, null: false, default: -> { "clock_timestamp()" }
    end

    add_index :audit_events, %i[occurred_at id], order: { occurred_at: :desc, id: :desc }, name: "index_audit_events_newest_first"
    add_index :audit_events, %i[actor_type actor_id occurred_at], name: "index_audit_events_on_actor"
    add_index :audit_events, %i[action occurred_at]

    add_check_constraint :audit_events, "actor_type IN ('operator', 'system')", name: "audit_events_actor_type_valid"
    add_check_constraint :audit_events, "(actor_type = 'system') = (actor_id IS NULL)", name: "audit_events_actor_id_matches_type"
    add_check_constraint :audit_events, "jsonb_typeof(changeset) = 'object'", name: "audit_events_changeset_is_object"

    create_function :audit_events_append_only
    create_trigger :audit_events_no_update_or_delete, on: :audit_events
    create_trigger :audit_events_no_truncate, on: :audit_events
  end
end
