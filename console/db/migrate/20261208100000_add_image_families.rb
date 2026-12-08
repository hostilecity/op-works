# Images come in families (ADR 0020, UBI-FAMILIES). Every image built so far is Debian 13, and so is every instance the
# console knows (OQ-5): both are recorded as debian13. An instance stays nullable, for a VM imported later by hand that
# no image names ("Unknown" until the owner sets it). The family's key is checked against config/image_families.yml by
# the app; the column checks its form.
#
# A Kamal deploy runs this while the previous release still serves, so nothing it reads goes away here: os_version
# (Debian's 13.2.0 or Ubuntu's 26.04.1) is added beside debian_version and filled from it, and images.family keeps its
# default for the old release's inserts. A later migration drops debian_version once no release reads it. The image
# alerts move to per-family keys in place, so an open one isn't resolved and raised again.
class AddImageFamilies < ActiveRecord::Migration[8.1]
  def change
    add_column :images, :family, :string, limit: 16, null: false, default: "debian13"
    add_check_constraint :images, "family ~ '^[a-z][a-z0-9]{1,15}$'", name: "images_family_key"
    add_index :images, [ :family, :promoted_at ]
    add_column :images, :os_version, :string, limit: 16

    add_column :instances, :family, :string, limit: 16
    add_check_constraint :instances, "family IS NULL OR family ~ '^[a-z][a-z0-9]{1,15}$'", name: "instances_family_key"

    reversible do |dir|
      dir.up do
        execute("UPDATE images SET os_version = debian_version")
        execute("UPDATE instances SET family = 'debian13'")
        execute("UPDATE alerts SET key = 'images.debian13.' || substring(key from 8) WHERE key IN ('images.overdue', 'images.gate_failed')")
      end
      dir.down do
        execute("UPDATE alerts SET key = 'images.' || substring(key from 17) WHERE key IN ('images.debian13.overdue', 'images.debian13.gate_failed')")
      end
    end
  end
end
