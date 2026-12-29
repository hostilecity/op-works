# Settings, SSH keys (SSH-KEYS): when an instance's keys (instances.ssh_keys) were last read there, none for those it was made
# with, and why the last try to read them didn't. The job type that reads them (ADR 0003).
class ReadSshKeys < ActiveRecord::Migration[8.1]
  def up
    add_column :instances, :ssh_keys_read_at, :datetime
    add_column :instances, :ssh_keys_unread, :string, limit: 300
    jobs { _1 | %w[ssh_keys_read] }
  end

  def down
    execute("DELETE FROM runs WHERE job_type = 'ssh_keys_read'")
    jobs { _1 - %w[ssh_keys_read] }
    remove_column :instances, :ssh_keys_unread
    remove_column :instances, :ssh_keys_read_at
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
