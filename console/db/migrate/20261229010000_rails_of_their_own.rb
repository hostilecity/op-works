# A tenant with rails of its own (RAILS-CREATE, ADR 0026): its rails' rows are what counts, each with how far it is, and its
# own network columns follow the first. An instance says which rail it is on, and a change which port it exposes or closes.
class RailsOfTheirOwn < ActiveRecord::Migration[8.1]
  def change
    add_column :tenants, :railed, :boolean, null: false, default: false
    change_table :tenant_rails, bulk: true do |t|
      t.text :note
      t.datetime :unassigned_at
      t.references :assign_change_request, foreign_key: { to_table: :change_requests, on_delete: :nullify }
    end
    add_column :instances, :rail, :string, limit: 16
    add_check_constraint :instances, "rail IN ('public', 'protected', 'private')", name: "instances_rail_known"
    # exposure: { "operation" => "expose" or "remove", "vm", "name", "ports", "protocol", "opens" => [{ "id", "from" }] }.
    # closing: what it closes, whether OPNsense lets the console end what is connected, and whether that was done (RailClosing).
    add_column :change_requests, :exposure, :jsonb
    add_column :change_requests, :closing, :jsonb
  end
end
