# Adding a key that opens every instance (SSH-KEYS): its kind of change. stranger: main lists it, but nobody added it in this console;
# the keys that main had before this are taken as they are.
class AddPersonalSshKeys < ActiveRecord::Migration[8.1]
  def up
    add_column :ssh_keys, :stranger, :boolean, null: false, default: false
    kinds { _1 | %w[ssh_key] }
  end

  # Refused while one is recorded: change records are history, never deleted to roll back.
  def down
    raise ActiveRecord::IrreversibleMigration, "change_requests holds ssh_key changes: they are history and stay" if select_value("SELECT count(*) FROM change_requests WHERE kind = 'ssh_key'").to_i.positive?

    kinds { _1 - %w[ssh_key] }
    remove_column :ssh_keys, :stranger
  end

  private

  def kinds(&) = list(:change_requests, "kind", "change_requests_kind", &)

  # Added to what each list holds by then, and only that taken off again: other changes add to them too.
  def list(table, column, name)
    had = connection.check_constraints(table).find { _1.name == name }.expression.scan(/'([^']+)'/).flatten
    remove_check_constraint table, name: name
    add_check_constraint table, "#{column} IN (#{yield(had).map { |value| "'#{value}'" }.join(', ')})", name: name
  end
end
