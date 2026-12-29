# SSH-KEYS, step 2: a deploy key goes on the instances that exist too. everywhere_at: since when that is approved for the key.
# ssh_keys_note: why the last try didn't put it on this instance. A kind of change that only adds a tenant's deploy key, and the job type
# that puts it on them (ADR 0003).
class PutDeployKeysOnInstances < ActiveRecord::Migration[8.1]
  def up
    add_column :ssh_keys, :everywhere_at, :datetime
    add_column :instances, :ssh_keys_note, :string, limit: 300
    kinds { _1 | %w[deploy_key] }
    jobs { _1 | %w[ssh_keys] }
  end

  # Refused while one is recorded: change records are history, never deleted to roll back.
  def down
    raise ActiveRecord::IrreversibleMigration, "change_requests holds deploy_key changes: they are history and stay" if select_value("SELECT count(*) FROM change_requests WHERE kind = 'deploy_key'").to_i.positive?

    kinds { _1 - %w[deploy_key] }
    execute("DELETE FROM runs WHERE job_type = 'ssh_keys'")
    jobs { _1 - %w[ssh_keys] }
    remove_column :instances, :ssh_keys_note
    remove_column :ssh_keys, :everywhere_at
  end

  private

  def kinds(&) = list(:change_requests, "kind", "change_requests_kind", &)

  def jobs(&) = list(:runs, "job_type", "runs_job_type_listed", &)

  # Added to what each list holds by then, and only that taken off again: other changes add to them too.
  def list(table, column, name)
    had = connection.check_constraints(table).find { _1.name == name }.expression.scan(/'([^']+)'/).flatten
    remove_check_constraint table, name: name
    add_check_constraint table, "#{column} IN (#{yield(had).map { |value| "'#{value}'" }.join(', ')})", name: name
  end
end
