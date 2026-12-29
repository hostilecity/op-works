# Rotating the console's own key (SSH-KEYS): each rotation, with the private halves sealed to the worker, and the job type that signs in
# with the new one (ADR 0003).
class RotateTheConsolesKey < ActiveRecord::Migration[8.1]
  def up
    create_table :console_key_rotations do |t|
      t.string :state, limit: 20, null: false, default: "asked"
      t.string :old_public_key, limit: 2048, null: false
      t.string :old_fingerprint, limit: 64, null: false
      t.string :new_public_key, limit: 2048
      t.string :new_fingerprint, limit: 64
      t.binary :old_box
      t.binary :new_box
      t.bigint :change_request_id
      t.bigint :removal_change_id
      t.bigint :approved_by_id
      t.datetime :approved_at
      t.bigint :backup_run_id
      t.jsonb :confirmed, null: false, default: []
      t.jsonb :given_up, null: false, default: []
      t.string :note, limit: 300
      t.datetime :next_try_at
      t.datetime :switched_at
      t.timestamps
      t.index "(true)", unique: true, where: "state NOT IN ('finished', 'stopped')", name: "index_console_key_rotations_one_open"
      t.check_constraint "state IN ('asked', 'putting', 'switched', 'clearing', 'stopping', 'finished', 'stopped')", name: "console_key_rotations_state"
    end
    jobs { _1 | %w[console_key] }
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "the console's key is being rotated: finish or stop it first" if select_value("SELECT count(*) FROM console_key_rotations WHERE state NOT IN ('finished', 'stopped')").to_i.positive?

    execute("DELETE FROM runs WHERE job_type = 'console_key'")
    jobs { _1 - %w[console_key] }
    drop_table :console_key_rotations
  end

  private

  def jobs(&) = list(:runs, "job_type", "runs_job_type_listed", &)

  # Added to what each list holds by then, and only that taken off again: other changes add to them too.
  def list(table, column, name)
    had = connection.check_constraints(table).find { _1.name == name }.expression.scan(/'([^']+)'/).flatten
    remove_check_constraint table, name: name
    add_check_constraint table, "#{column} IN (#{yield(had).map { |value| "'#{value}'" }.join(', ')})", name: name
  end
end
