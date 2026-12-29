# The fingerprints of the deploy keys that were taken off an instance (DEPLOY-KEY-INSTANCE), as main lists them. One that it is
# still known to have comes off it.
class AddOldDeployKeysToInstances < ActiveRecord::Migration[8.1]
  def change
    add_column :instances, :old_deploy_keys, :jsonb, null: false, default: []
  end
end
