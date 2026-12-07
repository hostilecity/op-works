# The OPNsense integration (ADR 0016, ACCESS-PROVIDER) joins the providers an integration row may hold.
class AllowOpnsenseIntegration < ActiveRecord::Migration[8.1]
  BEFORE = %w[vsphere github cloudflare state_bucket fleet_cmdb].freeze
  AFTER = [ *BEFORE, "opnsense" ].freeze

  def up = replace(AFTER)

  # The old check can't hold an opnsense row, so going back removes it, and its sealed credential with it.
  def down
    execute("DELETE FROM integrations WHERE provider = 'opnsense'")
    replace(BEFORE)
  end

  private

  def replace(providers)
    remove_check_constraint :integrations, name: "integrations_provider_known"
    add_check_constraint :integrations, "provider IN (#{providers.map { "'#{_1}'" }.join(', ')})", name: "integrations_provider_known"
  end
end
