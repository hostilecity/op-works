# Operator second factor (P1-ACCESS, FR-S.2, ADR 0006), as in fleet-cmdb: one TOTP authenticator per operator and its
# recovery codes.
class CreateSecondFactors < ActiveRecord::Migration[8.1]
  def change
    create_table :second_factors do |t|
      t.references :operator, null: false, foreign_key: true, index: { unique: true }
      t.text :secret, null: false # Active Record encryption: ciphertext only
      t.bigint :last_used_step # the newest 30-second step accepted, so a code works once
      t.integer :failed_attempts, null: false, default: 0
      t.datetime :failures_started_at
      t.datetime :locked_until
      t.datetime :enrolled_at, null: false
      t.datetime :last_accepted_at
      t.timestamps
    end

    create_table :second_factor_recovery_codes do |t|
      t.references :second_factor, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :code_digest, limit: 64, null: false # HMAC-SHA256, keyed from SECOND_FACTOR_KEY
      t.datetime :used_at
      t.datetime :created_at, null: false
      t.index %i[second_factor_id code_digest], unique: true, name: "index_second_factor_recovery_codes_on_digest"
    end
  end
end
