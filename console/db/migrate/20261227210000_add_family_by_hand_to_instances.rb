# Whether an instance's image family is what a person said (UBI-REQUEST): only that may be changed on its Settings tab.
class AddFamilyByHandToInstances < ActiveRecord::Migration[8.1]
  def change = add_column(:instances, :family_by_hand, :boolean, null: false, default: false)
end
