# Each change writes or deletes one instance file (P2-RESIZE-RETIRE, review R91-1, R91-3, R91-4). target_path names it, so
# one instance never has two pending changes (open, or merged and not applied yet), enforced by the database whatever
# the form checked. merged_at orders changes by when they reached main, which is what the file there says.
# guest_grows_disk records, for an applied request, whether main's cloud-init had the grow-root timer.
class AddTargetPathToChangeRequests < ActiveRecord::Migration[8.1]
  def up
    add_column :change_requests, :target_path, :string, limit: 255
    add_column :change_requests, :merged_at, :datetime
    add_column :change_requests, :guest_grows_disk, :boolean, null: false, default: false
    execute <<~SQL
      UPDATE change_requests SET target_path = COALESCE(files -> 0 -> 'delete' #>> '{}', 'tf-config/projects/' || project || '/instance_' || (files -> 0 -> 'write' ->> 'name') || '.tf');
      UPDATE change_requests SET merged_at = updated_at WHERE merge_sha IS NOT NULL;
    SQL
    change_column_null :change_requests, :target_path, false
    add_index :change_requests, :target_path, unique: true, name: "index_change_requests_pending_per_file",
              where: "state IN ('proposing', 'waiting_for_approval', 'applying') OR (state = 'failed' AND merge_sha IS NOT NULL)"
    add_index :change_requests, %i[target_path merged_at], name: "index_change_requests_on_target_path_and_merged_at"
  end

  def down
    remove_index :change_requests, name: "index_change_requests_on_target_path_and_merged_at"
    remove_index :change_requests, name: "index_change_requests_pending_per_file"
    remove_column :change_requests, :guest_grows_disk
    remove_column :change_requests, :merged_at
    remove_column :change_requests, :target_path
  end
end
