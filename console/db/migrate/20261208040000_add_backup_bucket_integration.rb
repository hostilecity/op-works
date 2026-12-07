# The Backup bucket integration (P5-AGENT, ADR 0018): where the backup_agent role writes database backups, and the keys
# and age identity that write and read them.
class AddBackupBucketIntegration < ActiveRecord::Migration[8.1]
  BEFORE = %w[vsphere github cloudflare state_bucket fleet_cmdb opnsense vm_access].freeze
  AFTER = [ *BEFORE, "backup_bucket" ].freeze

  def up = replace(AFTER)

  def down
    execute("DELETE FROM integrations WHERE provider = 'backup_bucket'")
    replace(BEFORE)
  end

  private

  def replace(providers)
    remove_check_constraint :integrations, name: "integrations_provider_known"
    add_check_constraint :integrations, "provider IN (#{providers.map { "'#{_1}'" }.join(', ')})", name: "integrations_provider_known"
  end
end
