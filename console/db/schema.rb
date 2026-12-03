# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_02_200100) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "operator_allowlist_entries", force: :cascade do |t|
    t.string "email", limit: 254, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_operator_allowlist_entries_on_email", unique: true
    t.check_constraint "email::text = lower(email::text)", name: "operator_allowlist_entries_email_lowercase"
  end

  create_table "operator_sessions", force: :cascade do |t|
    t.bigint "operator_id", null: false
    t.string "token_digest", limit: 64, null: false
    t.datetime "last_seen_at", null: false
    t.datetime "revoked_at"
    t.datetime "google_authenticated_at"
    t.datetime "second_factor_passed_at"
    t.text "pending_second_factor_secret"
    t.datetime "second_factor_replacement_approved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["operator_id"], name: "index_operator_sessions_on_operator_id"
    t.index ["token_digest"], name: "index_operator_sessions_on_token_digest", unique: true
  end

  create_table "operators", force: :cascade do |t|
    t.string "google_uid", limit: 255, null: false
    t.string "email", limit: 254, null: false
    t.string "name", limit: 255
    t.datetime "last_signed_in_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_operators_on_email"
    t.index ["google_uid"], name: "index_operators_on_google_uid", unique: true
  end

  create_table "second_factor_recovery_codes", force: :cascade do |t|
    t.bigint "second_factor_id", null: false
    t.string "code_digest", limit: 64, null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.index ["second_factor_id", "code_digest"], name: "index_second_factor_recovery_codes_on_digest", unique: true
  end

  create_table "second_factors", force: :cascade do |t|
    t.bigint "operator_id", null: false
    t.text "secret", null: false
    t.bigint "last_used_step"
    t.integer "failed_attempts", default: 0, null: false
    t.datetime "failures_started_at"
    t.datetime "locked_until"
    t.datetime "enrolled_at", null: false
    t.datetime "last_accepted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["operator_id"], name: "index_second_factors_on_operator_id", unique: true
  end

  add_foreign_key "operator_sessions", "operators"
  add_foreign_key "second_factor_recovery_codes", "second_factors", on_delete: :cascade
  add_foreign_key "second_factors", "operators"
end
