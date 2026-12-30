# An app goes online in one change (ONLINE-ONE-CHANGE): what the change is about beside its files, and when its sign-in was there.
class PutOnline < ActiveRecord::Migration[8.1]
  def change = add_column(:change_requests, :online, :jsonb)
end
