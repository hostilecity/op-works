# Operators, the sign-in allowlist and server-side sessions (P1-ACCESS, FR-S.3, ADR 0006), as in fleet-cmdb.
# Operators are keyed by their Google account (subject id); there are no passwords. Only emails on the allowlist can
# sign in. The session cookie carries only a random token; operator_sessions holds its digest, so signing out revokes
# the session even if a copy of the cookie survives.
class CreateOperators < ActiveRecord::Migration[8.1]
  def change
    create_table :operators do |t|
      t.string :google_uid, null: false, limit: 255
      t.string :email, null: false, limit: 254
      t.string :name, limit: 255
      t.datetime :last_signed_in_at
      t.timestamps
    end
    add_index :operators, :google_uid, unique: true
    add_index :operators, :email

    create_table :operator_allowlist_entries do |t|
      t.string :email, null: false, limit: 254
      t.timestamps
    end
    add_index :operator_allowlist_entries, :email, unique: true
    add_check_constraint :operator_allowlist_entries, "email = lower(email)", name: "operator_allowlist_entries_email_lowercase"

    create_table :operator_sessions do |t|
      t.references :operator, null: false, foreign_key: true
      t.string :token_digest, null: false, limit: 64
      t.datetime :last_seen_at, null: false
      t.datetime :revoked_at
      t.datetime :google_authenticated_at # the session's sign-in, or a later fresh Google sign-in
      t.datetime :second_factor_passed_at # the step-up window starts here
      t.text :pending_second_factor_secret # a key shown for setting up, encrypted, until checked or replaced
      t.datetime :second_factor_replacement_approved_at # moving to a new phone: when its own code was accepted
      t.timestamps
    end
    add_index :operator_sessions, :token_digest, unique: true
  end
end
