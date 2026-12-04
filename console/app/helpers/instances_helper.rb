module InstancesHelper
  # Links into fleet-cmdb's dashboard (P1-AGENTS, FR-1.3), or nil while its address isn't set. A host is found by its
  # hostname, the instance's name (cloud-init sets it), so a VM enrolled before the console existed is found too.
  def fleet_cmdb_host_url(instance) = fleet_cmdb_url("/?#{{ q: instance.name }.to_query}")

  # fleet-cmdb's own install and approval guide: the console never shows install commands.
  def fleet_cmdb_install_url = fleet_cmdb_url("/agents/install")

  def fleet_cmdb_url(path)
    base = Rails.configuration.x.console[:fleet_cmdb_dashboard_url].to_s.delete_suffix("/")
    uri = URI.parse(base)
    uri.is_a?(URI::HTTPS) && uri.host.present? && uri.path.blank? && uri.query.nil? ? "#{base}#{path}" : nil
  rescue URI::InvalidURIError
    nil
  end

  # The Agent cell on Instances: provisioned with the agent (a link to the host), not, or not declared.
  def instance_agent(instance)
    case instance.fleet_agent
    when true
      url = fleet_cmdb_host_url(instance)
      url ? link_to("With agent ↗", url, class: "text-primary", target: "_blank", rel: "noopener noreferrer", title: "#{instance.name} in fleet-cmdb") : "With agent"
    when false then "No agent"
    else "—"
    end
  end
  def instance_state(instance)
    return status(:warn, "Not created yet") unless instance.in_state
    return status(:warn, "Not in git") unless instance.in_git

    case instance.power_state
    when "on" then status(:ok, "Running")
    when "off" then status(:fail, "Stopped")
    when "suspended" then status(:warn, "Suspended")
    else status(:warn, "Unknown")
    end
  end
end
