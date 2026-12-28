# A change that failed before anything of it was done waits for its owner until it is made again or dismissed (UX-UNDER-WAY).
# Those that failed more than a day ago were read as over: they stay so.
class AddDismissalToChangeRequests < ActiveRecord::Migration[8.1]
  def up
    add_column :change_requests, :dismissed_at, :datetime
    add_column :change_requests, :dismissed_by_label, :string, limit: 254
    execute "UPDATE change_requests SET dismissed_at = CURRENT_TIMESTAMP WHERE state = 'failed' AND merge_sha IS NULL AND updated_at < CURRENT_TIMESTAMP - INTERVAL '1 day'"
  end

  def down
    remove_column :change_requests, :dismissed_by_label
    remove_column :change_requests, :dismissed_at
  end
end
