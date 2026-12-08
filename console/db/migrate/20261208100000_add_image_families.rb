# Images come in families (ADR 0020, UBI-FAMILIES). Every image built so far is Debian 13, and so is every instance the
# console knows (OQ-5): both are recorded as debian13. An instance stays nullable, for a VM imported later by hand that
# no image names ("Unknown" until the owner sets it). debian_version becomes os_version: Debian's 13.2.0 or Ubuntu's
# 26.04.1. The family's key is checked against config/image_families.yml by the app; the column checks its form.
class AddImageFamilies < ActiveRecord::Migration[8.1]
  def change
    add_column :images, :family, :string, limit: 16, null: false, default: "debian13"
    change_column_default :images, :family, from: "debian13", to: nil
    add_check_constraint :images, "family ~ '^[a-z][a-z0-9]{1,15}$'", name: "images_family_key"
    add_index :images, [ :family, :promoted_at ]
    rename_column :images, :debian_version, :os_version

    add_column :instances, :family, :string, limit: 16
    add_check_constraint :instances, "family IS NULL OR family ~ '^[a-z][a-z0-9]{1,15}$'", name: "instances_family_key"
    reversible { |dir| dir.up { execute("UPDATE instances SET family = 'debian13'") } }
  end
end
