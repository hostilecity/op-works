# What each gate of a build's test boot found (P3-GATES, FR-3.2): "ok" or why not, by gate, and the first that failed.
class AddGatesToImages < ActiveRecord::Migration[8.1]
  def change
    add_column :images, :gates, :jsonb, default: {}, null: false
    add_column :images, :failed_gate, :string, limit: 32
    add_check_constraint :images, "jsonb_typeof(gates) = 'object'", name: "images_gates_is_object"
  end
end
