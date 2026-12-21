# A volume's Grow on an instance that was off grows the disk, but its filesystem can't grow until the instance runs
# (owner, 2026-12-21): filesystem_ungrown_at says so, until the volumes run on the instance succeeds;
# filesystem_auto_started_at, when a plan that saw the instance running again started that run, once.
class AddFilesystemUngrownToChangeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :filesystem_ungrown_at, :datetime
    add_column :change_requests, :filesystem_auto_started_at, :datetime
  end
end
