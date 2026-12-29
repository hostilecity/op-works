# A deploy key belongs to one instance (DEPLOY-KEY-INSTANCE), on the instance's own record. Each instance that has its tenant's key
# keeps it as its own, and so does one it was approved for and that still waits for it, and one that has another tenant's, which it
# kept when it moved: nothing on an instance changes. The
# tenants' keys and tenants.deploy_key_not_needed stay where they are for the release that runs until this one does, and for a
# rollback: nothing here reads them but InstanceKey.carry_over!.
class GiveInstancesTheirDeployKeys < ActiveRecord::Migration[8.1]
  def up
    add_column :instances, :deploy_key, :jsonb
    add_check_constraint :instances, "deploy_key IS NULL OR jsonb_typeof(deploy_key) = 'object'", name: "instances_deploy_key_is_object"
    has = "instances.ssh_keys @> jsonb_build_array(jsonb_build_object('fingerprint', k.fingerprint))"
    [ "k.tenant = instances.tenant AND (k.everywhere_at IS NOT NULL OR #{has})", has ].each do |whose|
      execute <<~SQL
        UPDATE instances SET deploy_key = jsonb_strip_nulls(jsonb_build_object('public_key', k.public_key, 'fingerprint', k.fingerprint, 'by', k.made_by_label, 'at', to_char(k.made_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"')))
          FROM ssh_keys k
          WHERE k.kind = 'deploy' AND instances.deploy_key IS NULL AND instances.removed_at IS NULL AND #{whose}
      SQL
    end
  end

  def down
    remove_column :instances, :deploy_key
  end
end
