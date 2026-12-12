# What main's instance file says about a VM, as its project's latest plan read it (ACCESS-SEGMENTS, review of part 3):
# the port group its network_id names (network: public, protected, private or tenant), and, for a file in the console's
# own generated form, the values it was rendered from (file_values), so a file converted by hand to that form can be
# resized, retired and moved like one the console wrote.
class AddInstanceFileNetwork < ActiveRecord::Migration[8.1]
  def change
    add_column :instances, :network, :string, limit: 16
    add_column :instances, :file_values, :jsonb
    add_check_constraint :instances, "network IS NULL OR network IN ('public', 'protected', 'private', 'tenant')", name: "instances_network_known"
    add_check_constraint :instances, "file_values IS NULL OR jsonb_typeof(file_values) = 'object'", name: "instances_file_values_is_object"
  end
end
