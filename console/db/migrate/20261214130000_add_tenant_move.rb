# TENANT-MOVE (FR-6.7, FR-S.1, ADR 0023 point 5): a VM moves into another tenant across Terraform states.
#
# - root_holds: the roots a merged move holds until it's done or reverted, keyed by root path (tf-config/tenants/web,
#   tf-config/projects/network), so the network project, which has no tenants row, is held like a tenant's root. The
#   unique index makes a second hold on a root fail in the database, not only in code.
# - change_requests.move_step: the last step of a move that finished (target_applied, forgotten, network_applied,
#   restarted, addressed, dns, done); null before step 1 is done.
# - move_target_state: what the target root's state held under module.<vm> when the worker last looked (terraform state
#   list, under the target's lock), after a failed step 1 and after an abandon run: [] lets Revert be offered. Null when
#   not checked.
# - move_restore: what a Revert writes back: the source instance file's values and the access file's state before the
#   move (null when it had none).
# - move_change_request_id: a tidy or revert change's move.
# - The kinds tidy (the move's import and removed files deleted) and revert (its files put back), and the job type
#   abandon (terraform state rm of exactly a move's import addresses, ADR 0001's one exception, ADR 0003).
class AddTenantMove < ActiveRecord::Migration[8.1]
  KINDS = %w[request resize retire agent_version services access tenant move].freeze
  STEPS = %w[target_applied forgotten network_applied restarted addressed dns done].freeze
  JOBS = %w[plan apply image_build service_check service_apply backup_apply restore_test integration_check propose fleet_preregister fleet_retire service_propose alias_sync
            size_check backup_check restore tenant_assign tenant_unassign pull_close].freeze

  def up
    create_table :root_holds do |t|
      t.string :root, limit: 255, null: false
      t.references :change_request, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :held_at, null: false
      t.index :root, unique: true
      t.check_constraint "root ~ '^tf-config/(projects|tenants)/[a-z][a-z0-9-]{0,23}$'", name: "root_holds_root_path"
    end

    add_column :change_requests, :move_step, :string, limit: 16
    add_column :change_requests, :move_target_state, :jsonb
    add_column :change_requests, :move_checked_at, :datetime
    add_column :change_requests, :move_restore, :jsonb
    add_reference :change_requests, :move_change_request, foreign_key: { to_table: :change_requests, on_delete: :nullify }
    add_check_constraint :change_requests, "move_step IS NULL OR move_step IN (#{STEPS.map { "'#{_1}'" }.join(', ')})", name: "change_requests_move_step_known"
    add_check_constraint :change_requests, "move_target_state IS NULL OR jsonb_typeof(move_target_state) = 'array'", name: "change_requests_move_target_state_is_array"
    kinds(KINDS + %w[tidy revert])
    jobs(JOBS + %w[abandon])
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'abandon'")
    jobs(JOBS)
    execute("DELETE FROM change_requests WHERE kind IN ('tidy', 'revert')")
    kinds(KINDS)
    remove_check_constraint :change_requests, name: "change_requests_move_target_state_is_array"
    remove_check_constraint :change_requests, name: "change_requests_move_step_known"
    remove_reference :change_requests, :move_change_request, foreign_key: { to_table: :change_requests }
    remove_column :change_requests, :move_restore
    remove_column :change_requests, :move_checked_at
    remove_column :change_requests, :move_target_state
    remove_column :change_requests, :move_step
    drop_table :root_holds
  end

  private

  def jobs(list)
    remove_check_constraint :runs, name: "runs_job_type_listed"
    add_check_constraint :runs, "job_type IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "runs_job_type_listed"
  end

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
