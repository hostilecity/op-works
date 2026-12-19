# The GitHub App integration (RUNNER-REGISTRATION-SCOPE, ADR 0003 as amended): the console's GitHub integration for
# runner registration, beside the fine-grained token until GITHUB-APP-REPLACES-TOKEN.
class AddGithubAppIntegration < ActiveRecord::Migration[8.1]
  BEFORE = %w[vsphere github cloudflare state_bucket fleet_cmdb opnsense vm_access backup_bucket vsphere_network].freeze
  AFTER = [ *BEFORE, "github_app" ].freeze

  def up = replace(AFTER)

  def down
    execute("DELETE FROM integrations WHERE provider = 'github_app'")
    replace(BEFORE)
  end

  private

  def replace(keys)
    remove_check_constraint :integrations, name: "integrations_provider_known"
    add_check_constraint :integrations, "provider IN (#{keys.map { "'#{_1}'" }.join(', ')})", name: "integrations_provider_known"
  end
end
