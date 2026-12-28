# A change that failed before anything of it was done waits for its owner until it is made again or dismissed (UX-UNDER-WAY).
# Those that failed more than a day ago were read as over: they stay so, unless they can still be tried again
# (ChangeRequest.plan_again) or are known to be half done.
class AddDismissalToChangeRequests < ActiveRecord::Migration[8.1]
  def up
    add_column :change_requests, :dismissed_at, :datetime
    add_column :change_requests, :dismissed_by_label, :string, limit: 254
    execute <<~SQL.squish
      UPDATE change_requests SET dismissed_at = CURRENT_TIMESTAMP
      WHERE state = 'failed' AND updated_at < CURRENT_TIMESTAMP - INTERVAL '1 day' AND merge_sha IS NULL AND touched_at IS NULL AND volume_powered_off_at IS NULL
        AND NOT (pr_number IS NOT NULL AND (approved_at IS NOT NULL OR replan_head_sha IS NOT NULL)) AND NOT (kind = 'access_list' AND apply_run_id IS NOT NULL)
        AND NOT (joined_from IS NOT NULL AND approved_at IS NULL)
    SQL
  end

  def down
    remove_column :change_requests, :dismissed_by_label
    remove_column :change_requests, :dismissed_at
  end
end
