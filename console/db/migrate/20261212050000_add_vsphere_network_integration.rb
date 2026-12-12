# The ESXi host networking integration (ACCESS-SEGMENTS, ADR 0021 section 6): the owner's op-works-net account, which
# the host root's runs use for tenants' port groups.
class AddVsphereNetworkIntegration < ActiveRecord::Migration[8.1]
  BEFORE = %w[vsphere github cloudflare state_bucket fleet_cmdb opnsense vm_access backup_bucket].freeze
  AFTER = [ *BEFORE, "vsphere_network" ].freeze

  def up = replace(AFTER)

  def down
    execute("DELETE FROM integrations WHERE provider = 'vsphere_network'")
    replace(BEFORE)
  end

  private

  def replace(keys)
    remove_check_constraint :integrations, name: "integrations_provider_known"
    add_check_constraint :integrations, "provider IN (#{keys.map { "'#{_1}'" }.join(', ')})", name: "integrations_provider_known"
  end
end
