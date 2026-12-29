# Keys to take off an instance (SSH-KEYS), each kept until the instance was seen without it: who asked, and why the last try
# didn't. The job type that takes them off (ADR 0003).
class TakeSshKeysOff < ActiveRecord::Migration[8.1]
  def up
    create_table :ssh_key_removals do |t|
      t.references :instance, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :fingerprint, limit: 64, null: false
      t.string :key_name, limit: 255, null: false
      t.string :asked_by_label, limit: 254, null: false
      t.string :note, limit: 300
      t.datetime :done_at
      t.timestamps
      t.index %i[instance_id fingerprint], unique: true, where: "done_at IS NULL", name: "index_ssh_key_removals_pending"
    end
    jobs { _1 | %w[ssh_keys_remove] }
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'ssh_keys_remove'")
    jobs { _1 - %w[ssh_keys_remove] }
    drop_table :ssh_key_removals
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
