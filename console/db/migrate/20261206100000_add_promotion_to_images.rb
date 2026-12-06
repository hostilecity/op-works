# Promotion and retirement (P3-PROMOTE, FR-3.3): when an image became the default and who promoted it, and when its OVA
# was deleted; and the OVA each instance was created from, as its state records it (or its instance file declares).
class AddPromotionToImages < ActiveRecord::Migration[8.1]
  def change
    change_table :images, bulk: true do |t|
      t.datetime :promoted_at
      t.string :promoted_by_label, limit: 255
      t.datetime :retired_at
      t.index :promoted_at
    end
    add_column :instances, :ovf_path, :string, limit: 255
    add_check_constraint :images, "promoted_at IS NULL OR state = 'built'", name: "images_promoted_is_built"
  end
end
