# GITHUB-APP-REPLACES-TOKEN: the GitHub App integration does the infrastructure repository's work, so the fine-grained
# token integration goes. Its row, with its sealed token, is deleted, and the provider is no longer allowed. Its runs
# and audit entries stay. Revoke the token on GitHub too.
class RemoveGithubTokenIntegration < ActiveRecord::Migration[8.1]
  BEFORE = %w[vsphere github cloudflare state_bucket fleet_cmdb opnsense vm_access backup_bucket vsphere_network github_app].freeze
  AFTER = (BEFORE - [ "github" ]).freeze

  def up
    execute("DELETE FROM integrations WHERE provider = 'github'")
    replace(AFTER)
  end

  def down = replace(BEFORE)

  private

  def replace(keys)
    remove_check_constraint :integrations, name: "integrations_provider_known"
    add_check_constraint :integrations, "provider IN (#{keys.map { "'#{_1}'" }.join(', ')})", name: "integrations_provider_known"
  end
end
