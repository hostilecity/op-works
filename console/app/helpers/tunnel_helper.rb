# The Tunnel tab and Cloudflare Tunnel's dialogs (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8; mockups services-v3-tunnel*.html):
# the read's figures, each route's DNS state, and the outbound the tenant needs, as the console's records have them.
module TunnelHelper
  # The outbound Cloudflare Tunnel needs from its instance's tenant (the install dialog): what, why, the ports, and the
  # tenant's outbound rules that would cover it, by the OPNsense alias they name. A public tenant has HTTP and HTTPS out
  # built in (AccessPosture).
  Outbound = Data.define(:label, :detail, :ports, :aliases, :needs)
  OUTBOUND = [
    Outbound.new(label: "Cloudflare", detail: "Tunnel connections (QUIC, or HTTP/2 over TCP)", ports: "7844 tcp, udp", aliases: %w[Cloudflare], needs: [ [ 7844, "TCP" ], [ 7844, "UDP" ] ]),
    Outbound.new(label: "Cloudflare", detail: "Cloudflare's API; update checks are off", ports: "443/tcp", aliases: %w[Cloudflare], needs: [ [ 443, "TCP" ] ]),
    Outbound.new(label: "debian", detail: "apt and unattended-upgrades", ports: "80, 443", aliases: %w[debian], needs: [ [ 80, "TCP" ], [ 443, "TCP" ] ]),
    Outbound.new(label: "pkg.cloudflare.com", detail: "Cloudflare's apt repository, for install and updates", ports: "443/tcp", aliases: %w[pkg_cloudflare_com], needs: [ [ 443, "TCP" ] ])
  ].freeze

  # [Outbound, :in_place, :missing or :unknown] for the instance's tenant as main has its rules. A legacy tenant's
  # outbound isn't one file the console reads, so it isn't known.
  def tunnel_outbound(instance)
    tenant = Tenant.by_key(instance.tenant)
    return OUTBOUND.map { [ _1, :unknown ] } if tenant.nil? || tenant.legacy?

    egress = Array(ChangeRequest.tenant_access_state(tenant.key)&.fetch("egress", nil))
    web = AccessPosture.web_egress?(tenant.posture)
    OUTBOUND.map do |row|
      covered = row.needs.all? do |port, protocol|
        (web && [ 80, 443 ].include?(port) && protocol == "TCP") ||
          egress.any? { |e| row.aliases.any? { e["alias"].to_s.casecmp?(_1) } && tunnel_port?(e["ports"], port) && [ protocol, "TCP/UDP" ].include?(e["protocol"]) }
      end
      [ row, covered ? :in_place : :missing ]
    end
  end

  # Whether an egress rule's ports (443, or a range 8000:8010) include port.
  def tunnel_port?(ports, port)
    first, last = ports.to_s.split(":", 2).map(&:to_i)
    (first..(last || first)).cover?(port)
  end

  # A route's DNS state on the tab: [words, dot class, detail]. pending: the open change adds it; removing: it takes it
  # out; else the root's last plan's state of its record.
  def tunnel_dns(read, hostname, pending: nil)
    return [ "Pending", "off", pending ] if pending

    case read&.dns&.dig(hostname)
    when "in_place" then [ "In place", "", "Proxied CNAME to this tunnel" ]
    when "drifted" then [ "Drifted", "warn", "Changed in Cloudflare; the next apply puts it back" ]
    when "pending" then [ "Pending", "off", "Not applied yet" ]
    else [ "Not planned yet", "off", "Refresh plans its root" ]
    end
  end

  # The Connections tile: [words, dot class, detail].
  def tunnel_connections(read)
    return [ "Not read yet", "off", "Read every #{TunnelRead::EVERY.in_minutes.to_i} minutes" ] unless read&.read?
    return [ "Not known", "warn", read.unreachable? ? "The instance couldn't be reached" : "The last read failed" ] if read.unreachable? || read.failed?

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
