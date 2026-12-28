# What a change lets a tenant reach beside a service or an instance (SERVICE-REACH; ChangeReach): its rules, and when they
# were applied. nil for any other change, and for each from before.
class AddReachToChangeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :reach, :jsonb
  end
end
