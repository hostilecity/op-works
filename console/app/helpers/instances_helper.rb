module InstancesHelper
  # Links into fleet-cmdb's dashboard (P1-AGENTS, FR-1.3), or nil while its address isn't set. A host is found by
  # searching fleet-cmdb's fleet list for its hostname, which is the instance's name (cloud-init sets it on new VMs; the
  # VMs from before the console were named so too), so a VM enrolled before the console existed is found the same way.
  # The search matches part of a name or hostname, so the link says "Find" (review R81-2).
  def fleet_cmdb_host_url(instance) = fleet_cmdb_url("/?#{{ q: instance.name }.to_query}")

  # fleet-cmdb's own install and approval guide: the console never shows install commands.
  def fleet_cmdb_install_url = fleet_cmdb_url("/agents/install")

  def fleet_cmdb_url(path)
    base = Rails.configuration.x.console[:fleet_cmdb_dashboard_url].to_s.delete_suffix("/")
    uri = URI.parse(base)
    origin = uri.is_a?(URI::HTTPS) && uri.host.present? && uri.path.blank? && uri.query.nil? && uri.fragment.nil? && uri.userinfo.nil?
    origin ? "#{base}#{path}" : nil
  rescue URI::InvalidURIError
    nil
  end

  # The Agent cell on Instances: provisioned with the agent (with a link to find the host), not, or not declared.
  def instance_agent(instance)
    case instance.fleet_agent
    when true
      url = fleet_cmdb_host_url(instance)
      safe_join([ status(:ok, "With agent"), (tag.div(fleet_cmdb_link("Find in fleet-cmdb", url), class: "text-xs whitespace-nowrap") if url) ].compact)
    when false then "No agent"
    else "—"
    end
  end

  # A link into fleet-cmdb: a new tab, said in words to screen readers rather than only by the arrow (review R81-6).
  def fleet_cmdb_link(text, url)
    link_to(url, class: "text-primary", target: "_blank", rel: "noopener noreferrer") do
      safe_join([ text, " ", tag.span("↗", "aria-hidden": "true"), tag.span(" (opens in a new tab)", class: "sr-only") ])
    end
  end
  def instance_state(instance) = status(*instance_state_of(instance))

  # [status kind, words] for an instance's state, as Instances shows it and Overview counts it.
  def instance_state_of(instance)
    return [ :warn, "Not created yet" ] unless instance.in_state
    return [ :warn, "Not in git" ] unless instance.in_git

    case instance.power_state
    when "on" then [ :ok, "Running" ]
    when "off" then [ :fail, "Stopped" ]
    when "suspended" then [ :warn, "Suspended" ]
    else [ :warn, "Unknown" ]
    end
  end
end
