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

ActiveRecord::Schema[8.1].define(version: 2026_12_30_010000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "access_allow_list_members", force: :cascade do |t|
    t.bigint "access_allow_list_id", null: false
    t.string "email", limit: 254, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["access_allow_list_id", "email"], name: "index_access_list_members_on_list_and_email", unique: true
  end

  create_table "access_allow_lists", force: :cascade do |t|
    t.string "name", limit: 40, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_access_allow_lists_on_name", unique: true
  end

  create_table "alerts", force: :cascade do |t|
    t.string "key", limit: 128, null: false
    t.string "subject", limit: 255, null: false
    t.datetime "first_raised_at", null: false
    t.datetime "last_sent_at"
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_alerts_on_key", unique: true
  end

  create_table "audit_events", force: :cascade do |t|
    t.string "actor_type", limit: 32, null: false
    t.bigint "actor_id"
    t.string "actor_label", limit: 254, null: false
    t.string "action", limit: 64, null: false
    t.string "target_type", limit: 64
    t.bigint "target_id"
    t.string "target_label", limit: 254
    t.jsonb "changeset", default: {}, null: false
    t.string "secrets_changed", default: [], null: false, array: true
    t.string "request_id", limit: 255
    t.datetime "occurred_at", default: -> { "clock_timestamp()" }, null: false
    t.index ["action", "occurred_at"], name: "index_audit_events_on_action_and_occurred_at"
    t.index ["actor_type", "actor_id", "occurred_at"], name: "index_audit_events_on_actor"
    t.index ["occurred_at", "id"], name: "index_audit_events_newest_first", order: :desc
    t.check_constraint "(actor_type::text = 'system'::text) = (actor_id IS NULL)", name: "audit_events_actor_id_matches_type"
    t.check_constraint "actor_type::text = ANY (ARRAY['operator'::character varying::text, 'system'::character varying::text])", name: "audit_events_actor_type_valid"
    t.check_constraint "jsonb_typeof(changeset) = 'object'::text", name: "audit_events_changeset_is_object"
  end

  create_table "backup_checks", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "name", limit: 63, null: false
    t.string "kind", limit: 16, null: false
    t.string "state", limit: 16, null: false
    t.string "backup_method", limit: 16
    t.text "summary"
    t.jsonb "problems", default: [], null: false
    t.jsonb "details", default: {}, null: false
    t.datetime "last_backup_at"
    t.datetime "checked_at", null: false
    t.bigint "run_id"
    t.index ["run_id"], name: "index_backup_checks_on_run_id"
    t.index ["tenant", "name", "kind", "checked_at"], name: "index_backup_checks_on_tenant_name_kind_checked_at"
    t.check_constraint "jsonb_typeof(problems) = 'array'::text", name: "backup_checks_problems_is_array"
    t.check_constraint "kind::text = ANY (ARRAY['status'::character varying, 'restore_test'::character varying]::text[])", name: "backup_checks_kind_known"
    t.check_constraint "state::text = ANY (ARRAY['ok'::character varying, 'waiting'::character varying, 'problem'::character varying, 'failed'::character varying]::text[])", name: "backup_checks_state_known"
  end

  create_table "change_requests", force: :cascade do |t|
    t.string "root", limit: 64, null: false
    t.string "title", limit: 120, null: false
    t.jsonb "files", default: [], null: false
    t.string "state", limit: 32, default: "proposing", null: false
    t.string "requested_by_type", limit: 16, null: false
    t.bigint "requested_by_id"
    t.string "requested_by_label", limit: 254, null: false
    t.string "branch", limit: 120
    t.integer "pr_number"
    t.string "base_sha", limit: 40
    t.string "head_sha", limit: 40
    t.bigint "plan_run_id"
    t.string "plan_hash", limit: 64
    t.string "approved_plan_hash", limit: 64
    t.string "approved_head_sha", limit: 40
    t.string "approved_base_sha", limit: 40
    t.string "approved_by_label", limit: 254
    t.datetime "approved_at"
    t.string "merge_sha", limit: 40
    t.bigint "apply_run_id"
    t.string "ended_by_label", limit: 254
    t.text "failure"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", limit: 16, default: "request", null: false
    t.boolean "needs_power_off", default: false, null: false
    t.string "target_path", limit: 255, null: false
    t.datetime "merged_at"
    t.boolean "guest_grows_disk", default: false, null: false
    t.string "fleet_state", limit: 16
    t.text "fleet_note"
    t.bigint "fleet_host_id"
    t.bigint "fleet_run_id"
    t.string "source_root", limit: 64
    t.string "move_step", limit: 16
    t.jsonb "move_target_state"
    t.datetime "move_checked_at"
    t.jsonb "move_restore"
    t.bigint "move_change_request_id"
    t.bigint "superseded_by_id"
    t.string "replan_head_sha", limit: 40
    t.jsonb "joined_from"
    t.string "services_plan_hash", limit: 64
    t.string "volume_path", limit: 255
    t.datetime "volume_powered_off_at"
    t.datetime "filesystem_ungrown_at"
    t.datetime "filesystem_auto_started_at"
    t.jsonb "rebuild_data_lost"
    t.datetime "host_key_retrust_at"
    t.jsonb "rebuild_identity"
    t.jsonb "plan_summary"
    t.datetime "touched_at"
    t.boolean "touch_recorded", default: true, null: false
    t.string "renamed_from", limit: 64
    t.jsonb "rename_facts"
    t.string "rename_step", limit: 16
    t.jsonb "unmoved_files", default: [], null: false
    t.string "console_key", limit: 64
    t.string "detach_step", limit: 16
    t.jsonb "detach_facts"
    t.boolean "moves_swap", default: false, null: false
    t.string "plan_exact_hash", limit: 64
    t.string "put_back_root", limit: 64
    t.datetime "dismissed_at"
    t.string "dismissed_by_label", limit: 254
    t.jsonb "reach"
    t.jsonb "ssh_keys"
    t.jsonb "exposure"
    t.jsonb "closing"
    t.jsonb "rail_move"
    t.jsonb "online"
    t.index ["apply_run_id"], name: "index_change_requests_on_apply_run_id"
    t.index ["fleet_run_id"], name: "index_change_requests_on_fleet_run_id"
    t.index ["move_change_request_id"], name: "index_change_requests_on_move_change_request_id"
    t.index ["plan_run_id"], name: "index_change_requests_on_plan_run_id"
    t.index ["state"], name: "index_change_requests_on_state"
    t.index ["superseded_by_id"], name: "index_change_requests_on_superseded_by_id"
    t.index ["target_path", "merged_at"], name: "index_change_requests_on_target_path_and_merged_at"
    t.index ["target_path"], name: "index_change_requests_pending_per_file", unique: true, where: "(((state)::text = ANY (ARRAY[('proposing'::character varying)::text, ('waiting_for_approval'::character varying)::text, ('applying'::character varying)::text])) OR (((state)::text = 'failed'::text) AND (merge_sha IS NOT NULL)))"
    t.check_constraint "(volume_path IS NOT NULL) = (kind::text = ANY (ARRAY['volume_grow'::character varying, 'volume_delete'::character varying, 'volume_detach'::character varying]::text[]))", name: "change_requests_volume_path_for_its_kinds"
    t.check_constraint "(renamed_from IS NOT NULL) = (kind::text = 'rename'::text)", name: "change_requests_renamed_from_for_its_kind"
    t.check_constraint "detach_facts IS NULL OR jsonb_typeof(detach_facts) = 'object'::text", name: "change_requests_detach_facts_is_object"
    t.check_constraint "detach_step IS NULL OR (detach_step::text = ANY (ARRAY['unmounting'::character varying, 'unmounted'::character varying, 'merging'::character varying, 'detaching'::character varying, 'detached'::character varying]::text[]))", name: "change_requests_detach_step_known"
    t.check_constraint "fleet_state IS NULL OR (fleet_state::text = ANY (ARRAY['registering'::character varying::text, 'registered'::character varying::text, 'register_failed'::character varying::text, 'retiring'::character varying::text, 'retired'::character varying::text, 'absent'::character varying::text, 'by_hand'::character varying::text, 'unchecked'::character varying::text, 'retire_failed'::character varying::text]))", name: "change_requests_fleet_state_known"
    t.check_constraint "jsonb_typeof(files) = 'array'::text", name: "change_requests_files_is_array"
    t.check_constraint "kind::text = ANY (ARRAY['request'::character varying, 'resize'::character varying, 'retire'::character varying, 'agent_version'::character varying, 'services'::character varying, 'access'::character varying, 'tenant'::character varying, 'move'::character varying, 'tidy'::character varying, 'revert'::character varying, 'tenant_root'::character varying, 'access_migrate'::character varying, 'access_control'::character varying, 'access_list'::character varying, 'volume_add'::character varying, 'volume_attach'::character varying, 'volume_grow'::character varying, 'volume_delete'::character varying, 'rebuild'::character varying, 'rename'::character varying, 'volume_detach'::character varying, 'put_back'::character varying, 'deploy_key'::character varying, 'ssh_key'::character varying, 'rail_move'::character varying]::text[])", name: "change_requests_kind"
    t.check_constraint "move_step IS NULL OR (move_step::text = ANY (ARRAY['target_applied'::character varying, 'forgotten'::character varying, 'network_applied'::character varying, 'restarted'::character varying, 'addressed'::character varying, 'dns'::character varying, 'done'::character varying, 'closed'::character varying, 'carded'::character varying]::text[]))", name: "change_requests_move_step_known"
    t.check_constraint "move_target_state IS NULL OR jsonb_typeof(move_target_state) = 'array'::text", name: "change_requests_move_target_state_is_array"
    t.check_constraint "plan_summary IS NULL OR jsonb_typeof(plan_summary) = 'object'::text", name: "change_requests_plan_summary_is_object"
    t.check_constraint "rename_facts IS NULL OR jsonb_typeof(rename_facts) = 'object'::text", name: "change_requests_rename_facts_is_object"
    t.check_constraint "rename_step IS NULL OR (rename_step::text = ANY (ARRAY['renamed'::character varying, 'rules_updated'::character varying, 'hostnames_moved'::character varying, 'done'::character varying]::text[]))", name: "change_requests_rename_step_known"
    t.check_constraint "state::text <> 'applying'::text OR approved_plan_hash IS NOT NULL", name: "change_requests_applying_is_approved"
    t.check_constraint "jsonb_typeof(unmoved_files) = 'array'::text", name: "change_requests_unmoved_files_is_array"
    t.check_constraint "state::text = ANY (ARRAY['proposing'::character varying::text, 'waiting_for_approval'::character varying::text, 'applying'::character varying::text, 'applied'::character varying::text, 'rejected'::character varying::text, 'failed'::character varying::text, 'superseded'::character varying::text])", name: "change_requests_state"
  end

  create_table "change_steps", force: :cascade do |t|
    t.bigint "change_request_id", null: false
    t.bigint "apply_run_id", null: false
    t.bigint "run_id"
    t.string "name", limit: 32, null: false
    t.string "subject", limit: 64
    t.string "state", limit: 16, default: "running", null: false
    t.string "note", limit: 32
    t.integer "first_line"
    t.integer "last_line"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["apply_run_id", "id"], name: "index_change_steps_on_apply_run_id_and_id"
    t.index ["change_request_id", "id"], name: "index_change_steps_on_change_request_id_and_id"
    t.check_constraint "name::text ~ '^[a-z][a-z_]*$'::text", name: "change_steps_name_is_fixed"
    t.check_constraint "note IS NULL OR note::text ~ '^[a-z][a-z_]*$'::text", name: "change_steps_note_is_fixed"
    t.check_constraint "state::text = ANY (ARRAY['running'::character varying, 'done'::character varying, 'failed'::character varying, 'follows'::character varying]::text[])", name: "change_steps_state"
  end

  create_table "console_key_rotations", force: :cascade do |t|
    t.string "state", limit: 20, default: "asked", null: false
    t.string "old_public_key", limit: 2048, null: false
    t.string "old_fingerprint", limit: 64, null: false
    t.string "new_public_key", limit: 2048
    t.string "new_fingerprint", limit: 64
    t.binary "old_box"
    t.binary "new_box"
    t.bigint "change_request_id"
    t.bigint "removal_change_id"
    t.bigint "approved_by_id"
    t.datetime "approved_at"
    t.bigint "backup_run_id"
    t.jsonb "confirmed", default: [], null: false
    t.jsonb "given_up", default: [], null: false
    t.string "note", limit: 300
    t.datetime "next_try_at"
    t.datetime "switched_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "(true)", name: "index_console_key_rotations_one_open", unique: true, where: "((state)::text <> ALL ((ARRAY['finished'::character varying, 'stopped'::character varying])::text[]))"
    t.check_constraint "state::text = ANY (ARRAY['asked'::character varying, 'putting'::character varying, 'switched'::character varying, 'clearing'::character varying, 'stopping'::character varying, 'finished'::character varying, 'stopped'::character varying]::text[])", name: "console_key_rotations_state"
  end

  create_table "deploy_pauses", force: :cascade do |t|
    t.datetime "paused_at", null: false
    t.string "revision", limit: 64
    t.check_constraint "id = 1", name: "deploy_pauses_single_row"
  end

  create_table "docker_reads", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "name", limit: 63, null: false
    t.bigint "run_id"
    t.string "state", limit: 16, null: false
    t.datetime "read_at", null: false
    t.jsonb "found", default: {}, null: false
    t.datetime "found_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["run_id"], name: "index_docker_reads_on_run_id"
    t.index ["tenant", "name"], name: "index_docker_reads_on_tenant_and_name", unique: true
    t.check_constraint "jsonb_typeof(found) = 'object'::text", name: "docker_reads_found_shape"
    t.check_constraint "state::text = ANY (ARRAY['running'::character varying, 'down'::character varying, 'unreachable'::character varying, 'failed'::character varying]::text[])", name: "docker_reads_state_known"
  end

  create_table "heartbeats", primary_key: "name", id: { type: :string, limit: 32 }, force: :cascade do |t|
    t.datetime "beat_at", null: false
  end

  create_table "host_capacities", force: :cascade do |t|
    t.boolean "singleton", default: true, null: false
    t.integer "vcpus", null: false
    t.integer "memory_gb", null: false
    t.integer "disk_gb", null: false
    t.string "set_by_label", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["singleton"], name: "index_host_capacities_on_singleton", unique: true
    t.check_constraint "singleton", name: "host_capacities_one_row"
    t.check_constraint "vcpus >= 1 AND vcpus <= 4096 AND memory_gb >= 1 AND memory_gb <= 65536 AND disk_gb >= 1 AND disk_gb <= 1048576", name: "host_capacities_in_range"
  end

  create_table "images", force: :cascade do |t|
    t.string "version", limit: 64, null: false
    t.string "state", limit: 16, default: "building", null: false
    t.bigint "build_run_id", null: false
    t.string "commit_sha", limit: 40
    t.string "os_version", limit: 16
    t.string "iso_url", limit: 255
    t.string "iso_sha256", limit: 64
    t.string "ova_path", limit: 255
    t.string "ova_sha256", limit: 64
    t.string "agent_version", limit: 32
    t.text "packages"
    t.integer "package_count"
    t.datetime "built_at"
    t.text "failure"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "gates", default: {}, null: false
    t.string "failed_gate", limit: 32
    t.datetime "promoted_at"
    t.string "promoted_by_label", limit: 255
    t.datetime "retired_at"
    t.string "family", limit: 16, null: false
    t.index ["build_run_id"], name: "index_images_on_build_run_id"
    t.index ["family", "promoted_at"], name: "index_images_on_family_and_promoted_at"
    t.index ["promoted_at"], name: "index_images_on_promoted_at"
    t.index ["version"], name: "index_images_on_version", unique: true
    t.check_constraint "family::text ~ '^[a-z][a-z0-9]{1,15}$'::text", name: "images_family_key"
    t.check_constraint "jsonb_typeof(gates) = 'object'::text", name: "images_gates_is_object"
    t.check_constraint "promoted_at IS NULL OR state::text = 'built'::text", name: "images_promoted_is_built"
    t.check_constraint "state::text <> 'built'::text OR commit_sha IS NOT NULL AND iso_sha256 IS NOT NULL AND ova_path IS NOT NULL AND ova_sha256 IS NOT NULL AND built_at IS NOT NULL", name: "images_built_has_facts"
    t.check_constraint "state::text = ANY (ARRAY['building'::character varying::text, 'built'::character varying::text, 'failed'::character varying::text])", name: "images_state"
  end

  create_table "instance_drafts", id: :uuid, default: nil, force: :cascade do |t|
    t.bigint "operator_id", null: false
    t.bigint "change_request_id"
    t.jsonb "form", default: {}, null: false
    t.integer "reached", default: 0, null: false
    t.string "tried", default: [], null: false, array: true
    t.integer "revision", default: 0, null: false
    t.integer "next_row", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["change_request_id"], name: "index_instance_drafts_on_change_request_id"
    t.index ["operator_id"], name: "index_instance_drafts_on_operator_id"
    t.index ["updated_at"], name: "index_instance_drafts_on_updated_at"
    t.check_constraint "jsonb_typeof(form) = 'object'::text", name: "instance_drafts_form_is_object"
  end

  create_table "instance_services", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "name", limit: 63, null: false
    t.string "state", limit: 16, null: false
    t.jsonb "services", default: {}, null: false
    t.string "problem", limit: 500
    t.string "commit_sha", limit: 40, null: false
    t.datetime "synced_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["tenant", "name"], name: "index_instance_services_on_tenant_and_name", unique: true
    t.check_constraint "state::text = ANY (ARRAY['generated'::character varying, 'edited'::character varying, 'none'::character varying]::text[])", name: "instance_services_state_known"
  end

  create_table "instance_types", force: :cascade do |t|
    t.string "name", null: false
    t.integer "vcpus", null: false
    t.integer "memory_gb", null: false
    t.integer "disk_gb", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((name)::text)", name: "index_instance_types_on_lower_name", unique: true
    t.check_constraint "char_length(name::text) >= 1 AND char_length(name::text) <= 40", name: "instance_types_name_length"
    t.check_constraint "vcpus >= 1 AND vcpus <= 256 AND memory_gb >= 1 AND memory_gb <= 4096 AND disk_gb >= 1 AND disk_gb <= 65536", name: "instance_types_sizes_in_range"
  end

  create_table "instances", force: :cascade do |t|
    t.string "tenant", limit: 64, null: false
    t.string "name", limit: 64, null: false
    t.string "address", limit: 255, null: false
    t.boolean "in_git", default: false, null: false
    t.boolean "in_state", default: false, null: false
    t.string "planned_action", limit: 32
    t.string "power_state", limit: 32
    t.integer "num_cpus"
    t.integer "memory_mb"
    t.integer "disk_gb"
    t.string "ipv4", limit: 64
    t.string "dns_name", limit: 255
    t.string "guest_id", limit: 64
    t.string "os", limit: 64
    t.boolean "protected", default: false, null: false
    t.datetime "observed_at"
    t.bigint "last_plan_run_id"
    t.datetime "removed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "drift", default: [], null: false
    t.string "ovf_path", limit: 255
    t.string "family", limit: 16
    t.string "network", limit: 16
    t.jsonb "file_values"
    t.string "disk_label", limit: 32
    t.integer "disk_count"
    t.boolean "guest_grows_disk", default: false, null: false
    t.bigint "fleet_host_id"
    t.string "fleet_liveness", limit: 16
    t.datetime "fleet_read_at"
    t.string "mac_address", limit: 17
    t.string "console_key", limit: 64
    t.jsonb "system_disk"
    t.jsonb "old_copies", default: [], null: false
    t.datetime "first_in_state_at"
    t.datetime "stopped_at"
    t.string "stopped_by_label"
    t.datetime "power_seen_at"
    t.bigint "stop_owed_for"
    t.boolean "family_by_hand", default: false, null: false
    t.jsonb "ssh_keys"
    t.string "ssh_keys_note", limit: 300
    t.datetime "ssh_keys_read_at"
    t.string "ssh_keys_unread", limit: 300
    t.jsonb "deploy_key"
    t.jsonb "old_deploy_keys", default: [], null: false
    t.string "rail", limit: 16
    t.index ["last_plan_run_id"], name: "index_instances_on_last_plan_run_id"
    t.index ["name"], name: "index_instances_current_name", unique: true, where: "(removed_at IS NULL)"
    t.index ["tenant", "name"], name: "index_instances_on_tenant_and_name", unique: true
    t.check_constraint "deploy_key IS NULL OR jsonb_typeof(deploy_key) = 'object'::text", name: "instances_deploy_key_is_object"
    t.check_constraint "family IS NULL OR family::text ~ '^[a-z][a-z0-9]{1,15}$'::text", name: "instances_family_key"
    t.check_constraint "file_values IS NULL OR jsonb_typeof(file_values) = 'object'::text", name: "instances_file_values_is_object"
    t.check_constraint "jsonb_typeof(drift) = 'array'::text", name: "instances_drift_is_array"
    t.check_constraint "jsonb_typeof(old_copies) = 'array'::text", name: "instances_old_copies_is_array"
    t.check_constraint "network IS NULL OR (network::text = ANY (ARRAY['public'::character varying::text, 'protected'::character varying::text, 'private'::character varying::text, 'tenant'::character varying::text]))", name: "instances_network_known"
    t.check_constraint "planned_action IS NULL OR (planned_action::text = ANY (ARRAY['no-op'::character varying::text, 'update'::character varying::text, 'create'::character varying::text, 'delete'::character varying::text, 'replace'::character varying::text]))", name: "instances_planned_action_known"
    t.check_constraint "rail::text = ANY (ARRAY['public'::character varying, 'protected'::character varying, 'private'::character varying]::text[])", name: "instances_rail_known"
    t.check_constraint "system_disk IS NULL OR jsonb_typeof(system_disk) = 'object'::text", name: "instances_system_disk_is_object"
  end

  create_table "integrations", force: :cascade do |t|
    t.string "provider", limit: 32, null: false
    t.jsonb "settings", default: {}, null: false
    t.binary "credential_box"
    t.datetime "credential_set_at"
    t.datetime "credential_expires_at"
    t.bigint "last_check_run_id"
    t.string "last_check_state", limit: 16
    t.datetime "last_checked_at"
    t.datetime "last_success_at"
    t.jsonb "check_results", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["last_check_run_id"], name: "index_integrations_on_last_check_run_id"
    t.index ["provider"], name: "index_integrations_on_provider", unique: true
    t.check_constraint "(credential_box IS NULL) = (credential_set_at IS NULL)", name: "integrations_credential_has_time"
    t.check_constraint "jsonb_typeof(check_results) = 'array'::text", name: "integrations_check_results_is_array"
    t.check_constraint "jsonb_typeof(settings) = 'object'::text", name: "integrations_settings_is_object"
    t.check_constraint "last_check_state IS NULL OR (last_check_state::text = ANY (ARRAY['passed'::character varying::text, 'failed'::character varying::text]))", name: "integrations_check_state_valid"
    t.check_constraint "provider::text = ANY (ARRAY['vsphere'::character varying, 'cloudflare'::character varying, 'state_bucket'::character varying, 'fleet_cmdb'::character varying, 'opnsense'::character varying, 'vm_access'::character varying, 'backup_bucket'::character varying, 'vsphere_network'::character varying, 'github_app'::character varying]::text[])", name: "integrations_provider_known"
  end

  create_table "mac_addresses", force: :cascade do |t|
    t.integer "number", null: false
    t.string "address", limit: 17, null: false
    t.string "tenant", limit: 64, null: false
    t.string "instance_name", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["address"], name: "index_mac_addresses_on_address", unique: true
    t.index ["number"], name: "index_mac_addresses_on_number", unique: true
    t.check_constraint "address::text ~ '^00:50:56:[0-3][0-9a-f]:[0-9a-f]{2}:[0-9a-f]{2}$'::text", name: "mac_addresses_address_static"
    t.check_constraint "number >= 0 AND number <= 4194303", name: "mac_addresses_number_in_range"
  end

  create_table "maintenances", force: :cascade do |t|
    t.bigint "instance_id", null: false
    t.boolean "on", default: false, null: false
    t.bigint "tunnels", default: [], null: false, array: true
    t.string "changed_by_label", limit: 254
    t.datetime "changed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "answer"
    t.jsonb "last_json"
    t.index ["instance_id"], name: "index_maintenances_on_instance_id", unique: true
    t.check_constraint "\"on\" OR tunnels = '{}'::bigint[]", name: "maintenances_off_on_no_tunnel"
  end

  create_table "network_settings", force: :cascade do |t|
    t.jsonb "management", default: {}, null: false
    t.jsonb "baseline", default: {}, null: false
    t.datetime "read_at", null: false
    t.bigint "run_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "vpn_interface"
    t.check_constraint "jsonb_typeof(management) = 'object'::text AND jsonb_typeof(baseline) = 'object'::text", name: "network_settings_maps"
  end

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
    t.datetime "second_factor_valid_until"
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
    t.string "time_zone", limit: 64
    t.index ["email"], name: "index_operators_on_email"
    t.index ["google_uid"], name: "index_operators_on_google_uid", unique: true
  end

  create_table "opnsense_aliases", force: :cascade do |t|
    t.string "name", limit: 32, null: false
    t.string "alias_type", limit: 32, null: false
    t.string "description", limit: 255
    t.integer "entries"
    t.datetime "seen_at", null: false
    t.datetime "missing_since"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_opnsense_aliases_on_name", unique: true
  end

  create_table "port_exposures", force: :cascade do |t|
    t.bigint "instance_id", null: false
    t.string "name", limit: 31, null: false
    t.string "ports", default: [], null: false, array: true
    t.string "protocol", limit: 7, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["instance_id", "name"], name: "index_port_exposures_on_instance_id_and_name", unique: true
    t.check_constraint "cardinality(ports) >= 1 AND cardinality(ports) <= 16", name: "port_exposures_ports_given"
    t.check_constraint "protocol::text = ANY (ARRAY['TCP'::character varying, 'UDP'::character varying, 'TCP/UDP'::character varying]::text[])", name: "port_exposures_protocol_known"
  end

  create_table "postgres_reads", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "name", limit: 63, null: false
    t.bigint "run_id"
    t.datetime "read_at", null: false
    t.jsonb "data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["run_id"], name: "index_postgres_reads_on_run_id"
    t.index ["tenant", "name"], name: "index_postgres_reads_on_tenant_and_name", unique: true
    t.check_constraint "jsonb_typeof(data) = 'object'::text", name: "postgres_reads_data_is_object"
  end

  create_table "removed_ssh_keys", force: :cascade do |t|
    t.string "fingerprint", limit: 64, null: false
    t.string "name", limit: 255, null: false
    t.date "removed_on", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["fingerprint"], name: "index_removed_ssh_keys_on_fingerprint", unique: true
  end

  create_table "root_holds", force: :cascade do |t|
    t.string "root", limit: 255, null: false
    t.bigint "change_request_id", null: false
    t.datetime "held_at", null: false
    t.index ["change_request_id"], name: "index_root_holds_on_change_request_id"
    t.index ["root"], name: "index_root_holds_on_root", unique: true
    t.check_constraint "root::text ~ '^tf-config/(projects|tenants)/[a-z][a-z0-9-]{0,23}$'::text", name: "root_holds_root_path"
  end

  create_table "run_log_lines", force: :cascade do |t|
    t.bigint "run_id", null: false
    t.integer "position", null: false
    t.string "stream", limit: 8, default: "out", null: false
    t.text "text", null: false
    t.datetime "created_at", default: -> { "clock_timestamp()" }, null: false
    t.index ["run_id", "position"], name: "index_run_log_lines_on_run_id_and_position", unique: true
    t.check_constraint "stream::text = ANY (ARRAY['out'::character varying::text, 'console'::character varying::text])", name: "run_log_lines_stream_valid"
  end

  create_table "runner_reads", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "name", limit: 63, null: false
    t.bigint "run_id"
    t.string "state", limit: 16, null: false
    t.datetime "read_at", null: false
    t.jsonb "vm", default: {}, null: false
    t.jsonb "jobs", default: [], null: false
    t.jsonb "scanned_runs", default: [], null: false
    t.datetime "jobs_read_at"
    t.string "jobs_note", limit: 300
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["run_id"], name: "index_runner_reads_on_run_id"
    t.index ["tenant", "name"], name: "index_runner_reads_on_tenant_and_name", unique: true
    t.check_constraint "jsonb_typeof(jobs) = 'array'::text AND jsonb_typeof(scanned_runs) = 'array'::text AND jsonb_typeof(vm) = 'object'::text", name: "runner_reads_json_shapes"
    t.check_constraint "state::text = ANY (ARRAY['online'::character varying, 'busy'::character varying, 'offline'::character varying, 'unreachable'::character varying, 'failed'::character varying]::text[])", name: "runner_reads_state_known"
  end

  create_table "runs", force: :cascade do |t|
    t.string "job_type", limit: 32, null: false
    t.string "state", limit: 32, default: "queued", null: false
    t.jsonb "parameters", default: {}, null: false
    t.string "secret_names", default: [], null: false, array: true
    t.string "root", limit: 64
    t.string "commit_sha", limit: 40
    t.string "started_by_type", limit: 32, null: false
    t.bigint "started_by_id"
    t.string "started_by_label", limit: 254, null: false
    t.text "summary"
    t.string "failure_reason", limit: 64
    t.string "queued_job_id", limit: 64
    t.integer "exit_status"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "heartbeat_at"
    t.string "worker", limit: 255
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "agent_version", limit: 14
    t.datetime "parked_until"
    t.jsonb "ci_wait"
    t.jsonb "reboot"
    t.string "turn_roots", array: true
    t.jsonb "maintenance"
    t.jsonb "power"
    t.jsonb "cause"
    t.index ["job_type", "id"], name: "index_runs_failed_by_job_type", where: "((state)::text = 'failed'::text)"
    t.index ["created_at", "id"], name: "index_runs_newest_first", order: :desc
    t.index ["job_type", "created_at"], name: "index_runs_on_job_type_and_created_at"
    t.index ["root", "created_at"], name: "index_runs_on_root_and_created_at"
    t.index ["state", "heartbeat_at"], name: "index_runs_running_by_heartbeat", where: "((state)::text = 'running'::text)"
    t.check_constraint "(started_by_type::text = 'system'::text) = (started_by_id IS NULL)", name: "runs_started_by_id_matches_type"
    t.check_constraint "failure_reason IS NULL OR (failure_reason::text = ANY (ARRAY['interrupted'::character varying::text, 'not_queued'::character varying::text, 'exit_status'::character varying::text, 'error'::character varying::text, 'locked'::character varying::text, 'check_failed'::character varying::text, 'needs_approval'::character varying::text, 'refused'::character varying::text, 'rejected'::character varying::text, 'not_rebooted'::character varying::text, 'still_running'::character varying::text, 'no_sign_in'::character varying::text, 'not_known'::character varying::text, 'not_back'::character varying::text, 'lost'::character varying::text, 'not_switched'::character varying::text, 'switch_not_known'::character varying::text, 'tunnel_down'::character varying::text, 'not_stopped'::character varying::text, 'still_on'::character varying::text, 'not_started'::character varying::text, 'not_up'::character varying::text, 'power_not_known'::character varying::text]))", name: "runs_failure_reason_known"
    t.check_constraint "job_type::text = ANY (ARRAY['plan'::character varying, 'apply'::character varying, 'image_build'::character varying, 'service_check'::character varying, 'service_apply'::character varying, 'backup_apply'::character varying, 'restore_test'::character varying, 'integration_check'::character varying, 'propose'::character varying, 'fleet_preregister'::character varying, 'fleet_retire'::character varying, 'service_propose'::character varying, 'alias_sync'::character varying, 'size_check'::character varying, 'backup_check'::character varying, 'restore'::character varying, 'tenant_assign'::character varying, 'tenant_unassign'::character varying, 'pull_close'::character varying, 'abandon'::character varying, 'pull_reconcile'::character varying, 'service_install'::character varying, 'postgres_read'::character varying, 'postgres_maintenance'::character varying, 'postgres_upgrade'::character varying, 'backup_now'::character varying, 'runner_read'::character varying, 'runner_restart'::character varying, 'services_restart'::character varying, 'tunnel_read'::character varying, 'volumes'::character varying, 'reboot'::character varying, 'maintenance'::character varying, 'docker_read'::character varying, 'docker_prune'::character varying, 'container_logs'::character varying, 'system_disk'::character varying, 'old_copy'::character varying, 'power'::character varying, 'repository_read'::character varying, 'ssh_keys'::character varying, 'ssh_keys_read'::character varying, 'console_key'::character varying]::text[])", name: "runs_job_type_listed"
    t.check_constraint "jsonb_typeof(parameters) = 'object'::text", name: "runs_parameters_is_object"
    t.check_constraint "started_by_type::text = ANY (ARRAY['operator'::character varying::text, 'system'::character varying::text])", name: "runs_started_by_type_valid"
    t.check_constraint "state::text <> 'failed'::text OR failure_reason IS NOT NULL", name: "runs_failed_has_reason"
    t.check_constraint "state::text = ANY (ARRAY['queued'::character varying::text, 'running'::character varying::text, 'waiting_for_approval'::character varying::text, 'succeeded'::character varying::text, 'failed'::character varying::text, 'cancelled'::character varying::text])", name: "runs_state_valid"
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

  create_table "service_catalogs", force: :cascade do |t|
    t.string "commit_sha", limit: 40, null: false
    t.jsonb "entries", default: {}, null: false
    t.datetime "synced_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "service_checks", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "name", limit: 63, null: false
    t.bigint "run_id", null: false
    t.string "state", limit: 16, null: false
    t.integer "changed_tasks"
    t.string "commit_sha", limit: 40
    t.datetime "checked_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["run_id"], name: "index_service_checks_on_run_id"
    t.index ["tenant", "name", "checked_at"], name: "index_service_checks_on_tenant_and_name_and_checked_at"
    t.check_constraint "state::text = ANY (ARRAY['in_sync'::character varying, 'drifted'::character varying, 'failed'::character varying]::text[])", name: "service_checks_state_known"
  end

  create_table "service_secrets", force: :cascade do |t|
    t.string "name", limit: 63, null: false
    t.binary "box", null: false
    t.string "set_by_label", limit: 254, null: false
    t.datetime "set_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_service_secrets_on_name", unique: true
    t.check_constraint "name::text ~ '^[A-Z][A-Z0-9_]{0,62}$'::text", name: "service_secrets_name_shape"
  end

  create_table "size_samples", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "name", limit: 63, null: false
    t.string "kind", limit: 16, null: false
    t.string "subject", limit: 255, null: false
    t.bigint "bytes", null: false
    t.bigint "capacity"
    t.datetime "taken_at", null: false
    t.bigint "run_id"
    t.index ["run_id"], name: "index_size_samples_on_run_id"
    t.index ["taken_at"], name: "index_size_samples_on_taken_at"
    t.index ["tenant", "name", "taken_at"], name: "index_size_samples_on_instance_and_time"
    t.check_constraint "bytes >= 0 AND (capacity IS NULL OR capacity >= 0)", name: "size_samples_sizes_positive"
    t.check_constraint "kind::text = ANY (ARRAY['database'::character varying, 'filesystem'::character varying]::text[])", name: "size_samples_kind_known"
  end

  create_table "ssh_keys", force: :cascade do |t|
    t.string "kind", limit: 16, null: false
    t.string "tenant", limit: 64
    t.string "name", limit: 255, null: false
    t.string "public_key", limit: 2048, null: false
    t.string "fingerprint", limit: 64, null: false
    t.string "made_by_label"
    t.datetime "made_at"
    t.datetime "main_at"
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "everywhere_at"
    t.boolean "stranger", default: false, null: false
    t.jsonb "removing"
    t.datetime "off_since"
    t.index ["fingerprint"], name: "index_ssh_keys_personal", unique: true, where: "((kind)::text = 'personal'::text)"
    t.index ["tenant"], name: "index_ssh_keys_one_deploy_key", unique: true, where: "((kind)::text = 'deploy'::text)"
    t.check_constraint "(kind::text = ANY (ARRAY['personal'::character varying, 'deploy'::character varying]::text[])) AND (kind::text = 'deploy'::text) = (tenant IS NOT NULL)", name: "ssh_keys_kind"
  end

  create_table "tenant_rails", force: :cascade do |t|
    t.bigint "tenant_id", null: false
    t.string "key", limit: 63, null: false
    t.string "posture", limit: 16, null: false
    t.integer "vlan_id", null: false
    t.cidr "subnet", null: false
    t.string "state", limit: 24, null: false
    t.string "vlan_device", limit: 16
    t.string "interface_identifier", limit: 16
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "note"
    t.datetime "unassigned_at"
    t.bigint "assign_change_request_id"
    t.bigint "change_request_id"
    t.bigint "drop_change_request_id"
    t.datetime "held_until"
    t.index ["assign_change_request_id"], name: "index_tenant_rails_on_assign_change_request_id"
    t.index ["change_request_id"], name: "index_tenant_rails_on_change_request_id"
    t.index ["drop_change_request_id"], name: "index_tenant_rails_on_drop_change_request_id"
    t.index ["key"], name: "index_tenant_rails_on_key", unique: true
    t.index ["subnet"], name: "index_tenant_rails_on_subnet", unique: true
    t.index ["tenant_id", "posture"], name: "index_tenant_rails_on_tenant_id_and_posture", unique: true
    t.index ["vlan_id"], name: "index_tenant_rails_on_vlan_id", unique: true
    t.check_constraint "POSITION(('/'::text) IN (key)) = 0 OR split_part(key::text, '/'::text, 2) = posture::text", name: "tenant_rails_key_says_posture"
    t.check_constraint "key::text ~ '^[a-z][a-z0-9-]{0,23}(/(public|protected|private))?$'::text", name: "tenant_rails_key_shape"
    t.check_constraint "posture::text = ANY (ARRAY['public'::character varying, 'protected'::character varying, 'private'::character varying]::text[])", name: "tenant_rails_posture_known"
    t.check_constraint "state::text = ANY (ARRAY['creating'::character varying, 'awaiting_assignment'::character varying, 'ready'::character varying, 'deleting'::character varying]::text[])", name: "tenant_rails_state_known"
    t.check_constraint "vlan_id >= 2 AND vlan_id <= 4094 AND masklen(subnet::inet) = 28", name: "tenant_rails_vlan_and_28"
  end

  create_table "tenants", force: :cascade do |t|
    t.string "key", limit: 63, null: false
    t.string "posture", limit: 16
    t.integer "vlan_id"
    t.cidr "subnet"
    t.string "state", limit: 24
    t.string "vlan_device", limit: 16
    t.string "interface_identifier", limit: 16
    t.bigint "change_request_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "assign_change_request_id"
    t.text "note"
    t.bigint "delete_change_request_id"
    t.datetime "unassigned_at"
    t.string "name", limit: 24, null: false
    t.boolean "legacy", default: false, null: false
    t.string "root", limit: 255, null: false
    t.string "state_prefix", limit: 255, null: false
    t.boolean "root_written", default: false, null: false
    t.datetime "deleted_at"
    t.bigint "root_change_request_id"
    t.integer "root_resources"
    t.datetime "root_checked_at"
    t.jsonb "root_files"
    t.jsonb "root_port_groups"
    t.bigint "root_check_run_id"
    t.jsonb "drift", default: [], null: false
    t.boolean "deploy_key_not_needed", default: false, null: false
    t.boolean "railed", default: false, null: false
    t.index ["assign_change_request_id"], name: "index_tenants_on_assign_change_request_id"
    t.index ["change_request_id"], name: "index_tenants_on_change_request_id"
    t.index ["delete_change_request_id"], name: "index_tenants_on_delete_change_request_id"
    t.index ["key"], name: "index_tenants_on_key", unique: true
    t.index ["root_change_request_id"], name: "index_tenants_on_root_change_request_id"
    t.index ["root_check_run_id"], name: "index_tenants_on_root_check_run_id"
    t.index ["subnet"], name: "index_tenants_on_subnet", unique: true
    t.index ["vlan_id"], name: "index_tenants_on_vlan_id", unique: true
    t.check_constraint "deleted_at IS NULL OR legacy", name: "tenants_deleted_only_legacy"
    t.check_constraint "jsonb_typeof(drift) = 'array'::text", name: "tenants_drift_is_array"
    t.check_constraint "key::text =\nCASE\n    WHEN legacy THEN ('legacy/'::text || name::text)::character varying\n    ELSE name\nEND::text", name: "tenants_key_from_name"
    t.check_constraint "name::text ~ '^[a-z][a-z0-9-]{0,23}$'::text", name: "tenants_name_shape"
    t.check_constraint "\nCASE\n    WHEN legacy THEN posture IS NULL AND vlan_id IS NULL AND subnet IS NULL AND state IS NULL AND vlan_device IS NULL AND interface_identifier IS NULL\n    ELSE posture IS NOT NULL AND vlan_id IS NOT NULL AND subnet IS NOT NULL AND state IS NOT NULL\nEND", name: "tenants_network_only_new"
    t.check_constraint "root::text =\nCASE\n    WHEN legacy THEN 'tf-config/projects/'::text || name::text\n    ELSE 'tf-config/tenants/'::text || name::text\nEND AND state_prefix::text =\nCASE\n    WHEN legacy THEN 'projects/'::text || name::text\n    ELSE 'tenants/'::text || name::text\nEND", name: "tenants_root_from_name"
    t.check_constraint "vlan_id >= 2 AND vlan_id <= 4094 AND masklen(subnet::inet) = 28", name: "tenants_vlan_and_28"
    t.check_constraint "posture::text = ANY (ARRAY['public'::character varying, 'protected'::character varying, 'private'::character varying]::text[])", name: "tenants_posture_known"
    t.check_constraint "root_files IS NULL OR jsonb_typeof(root_files) = 'array'::text", name: "tenants_root_files_is_array"
    t.check_constraint "root_port_groups IS NULL OR jsonb_typeof(root_port_groups) = 'array'::text", name: "tenants_root_port_groups_is_array"
    t.check_constraint "state::text = ANY (ARRAY['creating'::character varying, 'awaiting_assignment'::character varying, 'ready'::character varying, 'deleting'::character varying]::text[])", name: "tenants_state_known"
  end

  create_table "tunnel_reads", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "name", limit: 63, null: false
    t.bigint "run_id"
    t.string "state", limit: 16
    t.datetime "read_at"
    t.jsonb "vm", default: {}, null: false
    t.jsonb "samples", default: [], null: false
    t.jsonb "dns", default: {}, null: false
    t.bigint "dns_run_id"
    t.datetime "dns_read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dns_run_id"], name: "index_tunnel_reads_on_dns_run_id"
    t.index ["run_id"], name: "index_tunnel_reads_on_run_id"
    t.index ["tenant", "name"], name: "index_tunnel_reads_on_tenant_and_name", unique: true
    t.check_constraint "jsonb_typeof(vm) = 'object'::text AND jsonb_typeof(samples) = 'array'::text AND jsonb_typeof(dns) = 'object'::text", name: "tunnel_reads_json_shapes"
    t.check_constraint "state IS NULL OR state::text = ANY (ARRAY['online'::character varying, 'degraded'::character varying, 'offline'::character varying, 'unreachable'::character varying, 'failed'::character varying]::text[])", name: "tunnel_reads_state_known"
  end

  create_table "volumes", force: :cascade do |t|
    t.string "tenant", limit: 63, null: false
    t.string "address", limit: 255, null: false
    t.string "path", limit: 255, null: false
    t.string "name", limit: 63, null: false
    t.integer "declared_gb"
    t.integer "recorded_gb"
    t.integer "real_gb"
    t.string "instance_name", limit: 63
    t.string "attached_to", limit: 63
    t.integer "unit_number"
    t.string "volumes_file", limit: 63
    t.bigint "last_plan_run_id"
    t.datetime "observed_at", null: false
    t.datetime "removed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "create_directories", default: true, null: false
    t.index ["last_plan_run_id"], name: "index_volumes_on_last_plan_run_id"
    t.index ["tenant", "address"], name: "index_volumes_on_tenant_and_address", unique: true
  end

  add_foreign_key "access_allow_list_members", "access_allow_lists", on_delete: :cascade
  add_foreign_key "backup_checks", "runs", on_delete: :nullify
  add_foreign_key "change_requests", "change_requests", column: "move_change_request_id", on_delete: :nullify
  add_foreign_key "change_requests", "change_requests", column: "superseded_by_id", on_delete: :nullify
  add_foreign_key "change_requests", "runs", column: "apply_run_id"
  add_foreign_key "change_requests", "runs", column: "fleet_run_id"
  add_foreign_key "change_requests", "runs", column: "plan_run_id"
  add_foreign_key "docker_reads", "runs", on_delete: :nullify
  add_foreign_key "images", "runs", column: "build_run_id"
  add_foreign_key "instance_drafts", "change_requests", on_delete: :cascade
  add_foreign_key "instance_drafts", "operators", on_delete: :cascade
  add_foreign_key "instances", "runs", column: "last_plan_run_id", on_delete: :nullify
  add_foreign_key "integrations", "runs", column: "last_check_run_id", on_delete: :nullify
  add_foreign_key "maintenances", "instances", on_delete: :cascade
  add_foreign_key "operator_sessions", "operators"
  add_foreign_key "port_exposures", "instances", on_delete: :cascade
  add_foreign_key "postgres_reads", "runs", on_delete: :nullify
  add_foreign_key "root_holds", "change_requests", on_delete: :cascade
  add_foreign_key "run_log_lines", "runs", on_delete: :cascade
  add_foreign_key "runner_reads", "runs", on_delete: :nullify
  add_foreign_key "second_factor_recovery_codes", "second_factors", on_delete: :cascade
  add_foreign_key "second_factors", "operators"
  add_foreign_key "service_checks", "runs"
  add_foreign_key "size_samples", "runs", on_delete: :nullify
  add_foreign_key "tenant_rails", "change_requests", column: "assign_change_request_id", on_delete: :nullify
  add_foreign_key "tenant_rails", "change_requests", column: "drop_change_request_id", on_delete: :nullify
  add_foreign_key "tenant_rails", "change_requests", on_delete: :nullify
  add_foreign_key "tenant_rails", "tenants", on_delete: :cascade
  add_foreign_key "tenants", "change_requests", column: "assign_change_request_id", on_delete: :nullify
  add_foreign_key "tenants", "change_requests", column: "delete_change_request_id", on_delete: :nullify
  add_foreign_key "tenants", "change_requests", column: "root_change_request_id", on_delete: :nullify
  add_foreign_key "tenants", "change_requests", on_delete: :nullify
  add_foreign_key "tenants", "runs", column: "root_check_run_id", on_delete: :nullify
  add_foreign_key "tunnel_reads", "runs", column: "dns_run_id", on_delete: :nullify
  add_foreign_key "tunnel_reads", "runs", on_delete: :nullify
  add_foreign_key "volumes", "runs", column: "last_plan_run_id", on_delete: :nullify

  create_function :audit_events_append_only, sql_definition: <<-'SQL'
      CREATE OR REPLACE FUNCTION public.audit_events_append_only()
       RETURNS trigger
       LANGUAGE plpgsql
      AS $function$
      BEGIN
        RAISE EXCEPTION 'audit_events is append-only: % is not allowed', TG_OP
          USING ERRCODE = 'insufficient_privilege';
      END;
      $function$
  SQL

  create_trigger :audit_events_no_truncate, sql_definition: <<-SQL
      CREATE TRIGGER audit_events_no_truncate BEFORE TRUNCATE ON public.audit_events FOR EACH STATEMENT EXECUTE FUNCTION audit_events_append_only()
  SQL

  create_trigger :audit_events_no_update_or_delete, sql_definition: <<-SQL
      CREATE TRIGGER audit_events_no_update_or_delete BEFORE DELETE OR UPDATE ON public.audit_events FOR EACH ROW EXECUTE FUNCTION audit_events_append_only()
  SQL
end
