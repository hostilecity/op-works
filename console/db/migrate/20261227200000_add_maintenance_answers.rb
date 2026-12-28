# What visitors get in maintenance (MAINTENANCE-JSON): the answer asked for, { code, body }, or null for the page; and the
# last JSON, kept for next time.
class AddMaintenanceAnswers < ActiveRecord::Migration[8.1]
  def change
    add_column :maintenances, :answer, :jsonb
    add_column :maintenances, :last_json, :jsonb
  end
end
