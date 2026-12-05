# Images the worker builds (P3-BUILD, FR-3.1, ADR 0005): one row per build, with what it recorded. Later phases add
# the gates and promotion (P3-GATES, P3-PROMOTE).
class CreateImages < ActiveRecord::Migration[8.1]
  def change
    create_table :images do |t|
      t.string :version, limit: 64, null: false
      t.string :state, limit: 16, null: false, default: "building"
      t.references :build_run, null: false, foreign_key: { to_table: :runs }
      t.string :commit_sha, limit: 40
      t.string :debian_version, limit: 16
      t.string :iso_url, limit: 255
      t.string :iso_sha256, limit: 64
      t.string :ova_path, limit: 255
      t.string :ova_sha256, limit: 64
      t.string :agent_version, limit: 32
      t.text :packages
      t.integer :package_count
      t.datetime :built_at
      t.text :failure
      t.timestamps
    end
    add_index :images, :version, unique: true
    add_check_constraint :images, "state IN ('building', 'built', 'failed')", name: "images_state"
    add_check_constraint :images, "state <> 'built' OR (commit_sha IS NOT NULL AND iso_sha256 IS NOT NULL AND ova_path IS NOT NULL AND ova_sha256 IS NOT NULL AND built_at IS NOT NULL)",
                         name: "images_built_has_facts"
  end
end
