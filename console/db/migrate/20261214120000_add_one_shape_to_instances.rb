# VM-ONE-SHAPE (FR-2.3, ADR 0023 point 9): every VM is in the one modules/vm, and Terraform grows every VM's disk.
#
# - disk_label and disk_count: what the root's last plan found in state for the VM's disks (disk[0].label, and how many),
#   which the conversion (bin/rails vms:convert_one_shape) writes into each instance file. Filled by the next plan.
# - guest_grows_disk: whether the VM's image grows its root filesystem by itself after a disk grow, which Resize says.
#   It was read from the request that created the VM; now it lives on the instance, so it moves with the row
#   (TENANT-MOVE). Copied here from each instance's creating request, as ChangeRequest.creating_request finds it: the
#   newest merged request for its file, when the instance is in git and the newest merged change for that file isn't a
#   retire (Instance#instance_file needs both). Plain SQL: the
#   models change with this migration.
class AddOneShapeToInstances < ActiveRecord::Migration[8.1]
  def up
    add_column :instances, :disk_label, :string, limit: 32
    add_column :instances, :disk_count, :integer
    add_column :instances, :guest_grows_disk, :boolean, default: false, null: false

    execute(<<~SQL.squish)
      UPDATE instances SET guest_grows_disk = TRUE
      FROM tenants
      WHERE tenants.key = instances.tenant AND instances.in_git AND instances.address = 'module.' || instances.name
        AND (SELECT kind FROM change_requests c WHERE c.target_path = tenants.root || '/instance_' || instances.name || '.tf' AND c.merged_at IS NOT NULL
             ORDER BY c.merged_at DESC, c.id DESC LIMIT 1) <> 'retire'
        AND (SELECT guest_grows_disk FROM change_requests c WHERE c.target_path = tenants.root || '/instance_' || instances.name || '.tf' AND c.merged_at IS NOT NULL
             AND c.kind = 'request' ORDER BY c.merged_at DESC, c.id DESC LIMIT 1)
    SQL
  end

  def down
    remove_column :instances, :guest_grows_disk
    remove_column :instances, :disk_count
    remove_column :instances, :disk_label
  end
end
