# The Tunnel tab and Cloudflare Tunnel's dialogs (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8; mockups services-v3-tunnel*.html):
# the read's figures and each route's DNS state, as the console's records have them.
module TunnelHelper
  # A route's DNS state on the tab: [words, dot class, detail]. pending: the open change adds it; removing: it takes it
  # out; else the root's last plan's state of its record.
  def tunnel_dns(read, hostname, pending: nil)
    return [ "Pending", "off", pending ] if pending

    case read&.dns&.dig(hostname)
    when "in_place" then [ "In place", "", "Proxied CNAME to this tunnel" ]
    when "drifted" then [ "Changed outside the console", "warn", tunnel_dns_fix(read, hostname) ]
    when "differs" then [ "Not as it should be", "warn", tunnel_dns_fix(read, hostname) ]
    when "pending" then [ "Pending", "off", "Not applied yet" ]
    else [ "Not read yet", "off", nil ]
    end
  end

  # Where a record is put right: Put it back on its tenant's page, where that has the button and it would do it; else the page.
  def tunnel_dns_fix(read, hostname)
    tenant = Tenant.current.find_by(key: read.tenant) or return
    form = PutBackRequest.new(tenant:)
    return link_to("Open #{tenant.label}", tenant_page_path(tenant), class: "lk") unless form.offered? && form.stop.nil? && TenantDifferences.new(tenant).restores_record?(hostname)

    safe_join([ link_to("Put it back", tenant_page_path(tenant, anchor: "drift_heading"), class: "lk"), " on #{tenant.label}'s page" ])
  end

  # The Connections tile: [words, dot class, detail].
  def tunnel_connections(read)
    return [ "Not read yet", "off", "Read every #{TunnelRead::EVERY.in_minutes.to_i} minutes" ] unless read&.read?
    return [ "Unknown", "warn", read.unreachable? ? "The instance couldn't be reached" : "The last read failed" ] if read.unreachable? || read.failed?

    vm = read.vm
    words = "#{vm['connections'] || 0} of #{TunnelRead::CONNECTIONS}"
    detail = [ vm["protocol"] && { "quic" => "QUIC", "http2" => "HTTP/2" }.fetch(vm["protocol"]), (vm["locations"].presence && "to #{vm['locations'].to_sentence}") ].compact.join(", ")
    detail = "cloudflared is #{vm['active_state'] || 'not running'}" if read.offline? && vm["active_state"] != "active"
    [ words, { "online" => "", "degraded" => "warn" }.fetch(read.state, "bad"), detail.presence ]
  end

  # The Requests tile: [value, detail].
  def tunnel_requests(read)
    hour = read&.last_hour or return [ "—", "Not read yet" ]

    errors = hour[:requests].positive? ? "#{(100.0 * hour[:errors] / hour[:requests]).round(1)}% errors at the origin" : "No requests"
    [ number_to_human(hour[:requests], units: { thousand: "k", million: "M" }, format: "%n %u", precision: 3, significant: true).strip, "#{errors}#{' · since cloudflared started' if hour[:since_start]}" ]
  end

  # "up 6 days", from when the unit became active.
  def tunnel_uptime(vm)
    since = Time.zone.parse(vm["active_since"].to_s) or return nil
    "up #{distance_of_time_in_words(since, Time.current)}"
  end

  # The change that created the tunnel: the oldest merged change of the instance's tunnel file since it was last deleted.
  def tunnel_created_by(instance)
    services_changes_of(instance).merged_newest_first.select(&:tunnel?).take_while(&:tunnel_values).last
  end

  # The latest runs of the instance's services changes and reads, for Recent runs.
  def tunnel_changes(instance) = services_changes_of(instance).order(id: :desc).limit(3)

  # Its services changes, those from before a rename included.
  def services_changes_of(instance) = ChangeRequest.through_renames(instance) { |name| Generated::ServicesFile.path_for(instance.tenant, name) }.where(kind: "services")
end
