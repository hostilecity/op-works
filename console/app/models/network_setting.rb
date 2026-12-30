# The network project's tenant settings as its last plan read them from main (ACCESS-V3): tenant_management, where SSH
# into every tenant comes from ({ name => { "interface", "net" } }), and tenant_baseline, what every tenant reaches
# besides DNS and time, whatever its posture ({ name => { "net", "port", "protocol" } }), both from
# tf-config/projects/network/networks.auto.tfvars, the values modules/tenant gets; and vpn_interface, its network_interfaces.vpn (VpnNetwork), or nil. The web app has no checkout, so the
# worker records them at each plan of main's network project (Runs::TerraformWork#terraform_plan with record_settings:
# a plan of main, or of the merged commit; never a pull request's head, which may hold older or unmerged values); the
# Network tabs' built-in rows read them here. One row, replaced each time.
class NetworkSetting < ApplicationRecord
  def self.latest = order(read_at: :desc, id: :desc).first

  # plan: a Runs::TerraformPlan of the network project. Only maps of plain values are kept; anything else is left out.
  def self.record!(plan, run: nil, now: Time.current)
    management = maps(plan.variable("tenant_management"), %w[interface net])
    baseline = maps(plan.variable("tenant_baseline"), %w[net port protocol])
    interfaces = plan.variable("network_interfaces")
    vpn_interface = interfaces["vpn"].to_s[VpnNetwork::INTERFACE] if interfaces.is_a?(Hash)
    transaction do
      connection.execute(sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "network_setting" ]))
      row = latest || new
      row.update!(management:, baseline:, vpn_interface:, read_at: now, run_id: run&.id)
      where.not(id: row.id).delete_all
      row
    end
  end

  def self.maps(value, keys)
    return {} unless value.is_a?(Hash)

    value.select { |name, entry| name.is_a?(String) && entry.is_a?(Hash) }.transform_values { |entry| entry.slice(*keys).transform_values(&:to_s) }
  end
  private_class_method :maps
end
