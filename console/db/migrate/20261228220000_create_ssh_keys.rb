# SSH-KEYS: the public keys that may sign in to the instances. A row is a personal key, as main lists it, or a tenant's deploy
# key, one per tenant. ssh_keys on a change and an instance: which keys its first boot was given. nil: from before this, or
# the plan didn't say.
class CreateSshKeys < ActiveRecord::Migration[8.1]
  def change
    create_table :ssh_keys do |t|
      t.string :kind, null: false, limit: 16
      t.string :tenant, limit: 64
      t.string :name, null: false, limit: 255
      t.string :public_key, null: false, limit: 2048
      t.string :fingerprint, null: false, limit: 64
      t.string :made_by_label
      t.datetime :made_at
      t.datetime :main_at
      t.datetime :used_at
      t.timestamps
      t.index :tenant, unique: true, where: "kind = 'deploy'", name: "index_ssh_keys_one_deploy_key"
      t.index :fingerprint, unique: true, where: "kind = 'personal'", name: "index_ssh_keys_personal"
      t.check_constraint "kind IN ('personal', 'deploy') AND (kind = 'deploy') = (tenant IS NOT NULL)", name: "ssh_keys_kind"
    end
    add_column :tenants, :deploy_key_not_needed, :boolean, null: false, default: false
    add_column :change_requests, :ssh_keys, :jsonb
    add_column :instances, :ssh_keys, :jsonb
  end
end
