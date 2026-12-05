# The size catalog and the host's totals (P2-SIZES, FR-2.1, OQ-1): settings an operator edits, each change audited.
class CreateInstanceTypesAndHostCapacities < ActiveRecord::Migration[8.1]
  def change
    create_table :instance_types do |t|
      t.string :name, null: false
      t.integer :vcpus, null: false
      t.integer :memory_gb, null: false
      t.integer :disk_gb, null: false
      t.timestamps
      t.index "lower(name)", unique: true, name: "index_instance_types_on_lower_name"
      t.check_constraint "vcpus BETWEEN 1 AND 256 AND memory_gb BETWEEN 1 AND 4096 AND disk_gb BETWEEN 1 AND 65536", name: "instance_types_sizes_in_range"
      t.check_constraint "char_length(name) BETWEEN 1 AND 40", name: "instance_types_name_length"
    end

    # One row: the host's totals, as the operator entered them.
    create_table :host_capacities do |t|
      t.boolean :singleton, null: false, default: true
      t.integer :vcpus, null: false
      t.integer :memory_gb, null: false
      t.integer :disk_gb, null: false
      t.string :set_by_label, null: false
      t.timestamps
      t.index :singleton, unique: true
      t.check_constraint "singleton", name: "host_capacities_one_row"
      t.check_constraint "vcpus BETWEEN 1 AND 4096 AND memory_gb BETWEEN 1 AND 65536 AND disk_gb BETWEEN 1 AND 1048576", name: "host_capacities_in_range"
    end
  end
end
