# Runs (P1-RUNS, FR-S.1, ADR 0003): every change is a run of one job type from a fixed list, with typed parameters,
# executed by the worker. Its log is kept line by line and streamed while it runs.
class CreateRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :runs do |t|
      t.string :job_type, null: false, limit: 32
      t.string :state, null: false, default: "queued", limit: 32
      t.jsonb :parameters, null: false, default: {}
      # Names of the secrets the run was given. Never their values.
      t.string :secret_names, array: true, null: false, default: []
      t.string :project, limit: 64 # the project it acts on, for filtering (FR-0.x), when it has one
      t.string :commit_sha, limit: 40
      t.string :started_by_type, null: false, limit: 32 # operator or system
      t.bigint :started_by_id
      t.string :started_by_label, null: false, limit: 254 # who it was then, as in the audit log
      t.text :summary # a plan or diff summary
      t.string :failure_reason, limit: 64 # interrupted, not_queued, exit_status, error, locked
      t.string :queued_job_id, limit: 64 # the Active Job id once queued; a run that never got one is ended (Runs.recover_interrupted!)
      t.integer :exit_status
      t.datetime :started_at
      t.datetime :finished_at
      # The running worker's sign of life: a running run whose heartbeat stops is ended as interrupted (NFR-2).
      t.datetime :heartbeat_at
      t.string :worker, limit: 255 # host and pid of the worker running it, for the log
      t.timestamps
    end
    add_index :runs, %i[created_at id], order: { created_at: :desc, id: :desc }, name: "index_runs_newest_first"
    add_index :runs, %i[state heartbeat_at], where: "state = 'running'", name: "index_runs_running_by_heartbeat"
    add_index :runs, %i[job_type created_at]
    add_index :runs, %i[project created_at]

    add_check_constraint :runs, "state IN ('queued', 'running', 'waiting_for_approval', 'succeeded', 'failed', 'cancelled')", name: "runs_state_valid"
    add_check_constraint :runs, "job_type IN ('plan', 'apply', 'image_build', 'service_check', 'service_apply', 'backup_apply', 'restore_test')",
                         name: "runs_job_type_listed"
    add_check_constraint :runs, "started_by_type IN ('operator', 'system')", name: "runs_started_by_type_valid"
    add_check_constraint :runs, "(started_by_type = 'system') = (started_by_id IS NULL)", name: "runs_started_by_id_matches_type"
    add_check_constraint :runs, "jsonb_typeof(parameters) = 'object'", name: "runs_parameters_is_object"
    add_check_constraint :runs, "state <> 'failed' OR failure_reason IS NOT NULL", name: "runs_failed_has_reason"
    add_check_constraint :runs, "failure_reason IS NULL OR failure_reason IN ('interrupted', 'not_queued', 'exit_status', 'error', 'locked')",
                         name: "runs_failure_reason_known"

    create_table :run_log_lines do |t|
      t.references :run, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.integer :position, null: false # 1, 2, 3 ... per run
      t.string :stream, null: false, default: "out", limit: 8 # out (command output) or console (the worker's own notes)
      t.text :text, null: false # already masked: no secret value is ever stored
      t.datetime :created_at, null: false, default: -> { "clock_timestamp()" }
      t.index %i[run_id position], unique: true
    end
    add_check_constraint :run_log_lines, "stream IN ('out', 'console')", name: "run_log_lines_stream_valid"
  end
end
