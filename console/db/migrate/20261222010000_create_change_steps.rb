# A change's steps as the worker takes them (CHANGE-STEPS): what each was, when it ran and which lines of its run's log
# are its own. No foreign keys: checking one would lock the change's or the run's row for as long as a caller's
# transaction lasts, and recording a step never makes the work wait.
class CreateChangeSteps < ActiveRecord::Migration[8.1]
  def change
    create_table :change_steps do |t|
      t.bigint :change_request_id, null: false
      t.bigint :apply_run_id, null: false
      t.bigint :run_id
      t.string :name, limit: 32, null: false
      t.string :subject, limit: 64
      t.string :state, limit: 16, null: false, default: "running"
      t.string :note, limit: 32
      t.integer :first_line
      t.integer :last_line
      t.datetime :started_at
      t.datetime :finished_at
      t.timestamps
      t.index [ :change_request_id, :id ]
      t.index [ :apply_run_id, :id ]
      t.check_constraint "state IN ('running', 'done', 'failed', 'follows')", name: "change_steps_state"
      t.check_constraint "name ~ '^[a-z][a-z_]*$'", name: "change_steps_name_is_fixed"
      t.check_constraint "note IS NULL OR note ~ '^[a-z][a-z_]*$'", name: "change_steps_note_is_fixed"
    end
  end
end
