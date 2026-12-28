# An instance moves between its tenant's rails (RAILS-MOVE, ADR 0026 section 9): what the change closes, opens and keeps with how far it
# is, and until when the rail that it left takes nothing new.
class MoveBetweenRails < ActiveRecord::Migration[8.1]
  # What each of these lists gets. Added to what it holds by then, since other changes add to it too.
  ADDED = { "kind" => [ "change_requests_kind", %w[rail_move] ], "move_step" => [ "change_requests_move_step_known", %w[closed carded] ] }.freeze

  def change
    add_column :change_requests, :rail_move, :jsonb
    add_column :tenant_rails, :held_until, :datetime
    reversible do |way|
      way.up { ADDED.each { |column, (name, values)| list(column, name) { _1 | values } } }
      way.down { ADDED.each { |column, (name, values)| list(column, name) { _1 - values } } }
    end
  end

  private

  def list(column, name)
    had = connection.check_constraints(:change_requests).find { _1.name == name }.expression.scan(/'([^']+)'/).flatten
    listed = "#{column} IN (#{yield(had).map { |value| "'#{value}'" }.join(', ')})"
    remove_check_constraint :change_requests, name: name
    add_check_constraint :change_requests, (column == "move_step" ? "move_step IS NULL OR #{listed}" : listed), name: name
  end
end
