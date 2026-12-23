# Whether a volume's file has Terraform make its folder (create_directories), which is the volume's own for good: a change
# of it would replace the disk. Every one until now has true (Generated::InstanceFile.volume_values).
class AddCreateDirectoriesToVolumes < ActiveRecord::Migration[8.1]
  def change = add_column(:volumes, :create_directories, :boolean, null: false, default: true)
end
