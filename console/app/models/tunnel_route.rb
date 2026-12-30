# Add, edit or remove a route on an instance's Tunnel tab (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8; mockup
# services-v3-tunnel-route.html). A route is a hostname in any zone the Cloudflare token can edit (TUNNEL-ZONES) and a target: an instance, a port and a
# scheme. Each is one change of the instance's services file (the route) and, when a hostname comes or goes, its tunnel
# file (the record), through ServicesRequest: planned, approved, then Terraform applies the record and Ansible the
# configuration. An edit changes the target or the scheme only; a new hostname is a new route. Access rules are never
# touched: they are managed on the Network tabs as for any instance (owner, 2026-12-17).
class TunnelRoute
  include ActiveModel::Model

  OPERATIONS = %w[add edit remove].freeze
  LABEL = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/

  attr_reader :instance, :operation, :hostname, :label, :zone, :vm, :port, :scheme

  validate :operation_known
  validate :route_fits, if: -> { errors.none? }
  validate :request_fits, if: -> { errors.none? }

  # params: hostname (the name before the zone) and zone for add; route (its hostname) for edit and remove; vm, port and
  # scheme for add and edit.
  # install: the ServicesRequest that installs the tunnel in the same change (OnlineRequest): it has no route yet.
  def initialize(instance:, operation:, params: {}, install: nil)
    @instance = instance
    @install = install
    @operation = operation.to_s
    params = params.to_h.stringify_keys
    @label = params["hostname"].to_s.strip.downcase.delete_suffix(".")
    @zone = params["zone"].to_s.strip.downcase.presence || dns_zone
    @hostname = @operation == "add" ? [ @label, @zone ].compact_blank.join(".") : params["route"].to_s.strip.downcase
    route = existing || {}
    @vm = params.key?("vm") ? params["vm"].to_s.strip : route["vm"]
    @port = params.key?("port") ? params["port"].to_s.strip : route["port"]&.to_s
    @scheme = params["scheme"].presence_in(ServiceCatalog::SCHEMES) || route["scheme"] || "https"
  end

  def request = (@request ||= install || ServicesRequest.new(instance:))

  # Why the dialog can't open a change, or nil. Remove may, of a route whose takeover stopped (TUNNEL-ROUTE-TAKEOVER).
  def refusal = blocked.refusal

  def open_change = blocked.pending_change

  # The stopped change that a Remove takes the place of, or nil.
  def stopped = blocked.stopped_takeover

  # The tunnel's inputs as main has them, and its routes, sorted by hostname.
  def tunnel = install ? {} : request.current[ServiceCatalog::TUNNEL]

  def routes = Array(tunnel.to_h["routes"]).sort_by { _1["hostname"] }

  def existing = routes.find { _1["hostname"] == hostname }

  # The tunnel's zone: its file's on main (the zone of the instance's own record when it was installed).
  def dns_zone = install ? request.tunnel_zone : request.tunnel_on_main&.fetch("dns_zone", nil)

  # The zones Add route offers, the tunnel's own first: every one the Cloudflare token can edit. None without the tunnel's own, which
  # each plan of its root reads, and only that one unless they are all in the tunnel's account: another account's hostname can't
  # point to it.
  def zones
    return @zones if @zones

    names = Integrations::Cloudflare.zones.to_a.map(&:name)
    own = names & [ dns_zone ].compact
    together = own.any? && (install || Integrations::Cloudflare.account_id == request.tunnel_on_main["account_id"])
    @zones = together ? own | names : own
  end

  # Their hostnames on another tunnel when Cloudflare was last tested: { hostname => target }. Adding one moves it here
  # (TUNNEL-ROUTE-TAKEOVER); the change says what its record is when it is planned.
  def elsewhere = Integrations::Cloudflare.zones.to_a.select { zones.include?(_1.name) }.map(&:tunneled).reduce({}, :merge).except(*routes.map { _1["hostname"] })

  # The zone of a route's record that the Cloudflare token can't edit now, or nil. The tunnel's own is none of these, and a check
  # that hasn't passed says nothing of any (as Runs::TunnelTakeover#unreached?).
  def lost_zone(host = hostname)
    zone = request.tunnel_on_main.to_h.dig("zones", host, "name")
    zone if zone && Integrations::Cloudflare.zones&.none? { _1.name == zone }
  end

  # Why no route can be added, or this one removed, while another is in a zone the token can't edit, or nil: Terraform reads
  # that one's record in every plan.
  def held
    other = routes.map { _1["hostname"] }.find { _1 != hostname && lost_zone(_1) } or return
    way = lost_zone ? "Give the token that zone first." : "Give the token that zone, or remove #{operation == 'add' ? 'the' : 'that'} route#{' first' unless operation == 'add'}."
    "The Cloudflare token can't edit #{lost_zone(other)} any more, so nothing#{' else' unless operation == 'add'} can be #{operation == 'add' ? 'added' : 'removed'} while #{other} is a route. #{way}"
  end

  # Where the route's record pointed before it was taken over, or nil for one the console made.
  def pointed_to = request.tunnel_on_main.to_h.dig("takeovers", hostname, "from")

  # The instances a route may reach: every current one.
  def targets = Instance.current.order(:name).pluck(:name).uniq

  # Its services change with the route in it, for a change that has more than it (OnlineRequest).
  def with_route = changed

  # Add found the hostname on another route: the tab opens that route's Edit instead.
  def duplicate? = errors.added?(:base, :duplicate)

  def title
    case operation
    when "add" then "Route #{hostname} to #{vm}:#{port} on #{instance.name}'s tunnel"
    when "edit" then "Route #{hostname} to #{vm}:#{port} (#{scheme.upcase}) on #{instance.name}'s tunnel"
    else "Remove route #{hostname} from #{instance.name}'s tunnel"
    end
  end

  # The change, or nil with errors: those ServicesRequest finds (an open change, say) and this form's own.
  def submit!(actor:)
    return nil unless valid?

    change = request.submit!(actor:, title: title.first(120))
    request.errors.each { errors.add(:base, _1.message) } unless change
    change
  end

  private

  attr_reader :install

  def blocked = operation == "remove" && existing ? changed : request

  def changed = @changed ||= install ? install.routing(new_routes) : ServicesRequest.new(instance:, services: request.current.merge(ServiceCatalog::TUNNEL => tunnel.except("routes").merge(new_routes.any? ? { "routes" => new_routes } : {})))

  def operation_known
    errors.add(:base, "That isn't a route operation.") unless OPERATIONS.include?(operation)
    errors.add(:base, "Cloudflare Tunnel isn't on #{instance.name}.") unless tunnel
  end

  def route_fits
    return errors.add(:base, "#{hostname.presence || 'That route'} isn't one of #{instance.name}'s routes.") if operation != "add" && existing.nil?
    return (errors.add(:base, held) if held) if operation == "remove"

    if operation == "add"
      return errors.add(:base, :duplicate, message: "#{hostname} is already a route: edit it instead.") if existing
      return errors.add(:hostname, "must be a name such as shadetree, or app.staging, without the zone") unless LABEL.match?(label)
      return errors.add(:zone, no_such_zone) unless zones.include?(zone)
      return errors.add(:hostname, "#{hostname} isn't a valid hostname") unless ServiceCatalog::HOSTNAME.match?(hostname)

      use = HostnameUse.of_instance(hostname)
      return errors.add(:hostname, "#{use.words}. Choose another") if use
      return errors.add(:hostname, "#{hostname} is a zone of its own: its records are there") if HostnameUse.domain?(hostname)

      right = Integrations::Cloudflare.zone_of(hostname).name
      return errors.add(:zone, "#{hostname} belongs in #{right}: choose that zone") unless right == zone

      return errors.add(:base, held) if held
    end
    errors.add(:vm, "must be a current instance") unless targets.include?(vm)
    errors.add(:port, "must be a port from 1 to 65535") unless port.to_s.match?(/\A\d{1,5}\z/) && (1..65_535).cover?(port.to_i)
  end

  def no_such_zone
    return "#{zone} isn't a zone the Cloudflare token can edit in the tunnel's account" if zones.any?

    dns_zone.nil? || zone == dns_zone ? "#{zone} isn't a zone the Cloudflare token can edit" : "#{zone} can't be used: the Cloudflare token can't edit #{dns_zone}, the tunnel's own zone"
  end

  def request_fits
    @request = changed
    @request.errors.each { errors.add(:base, _1.message) } unless @request.valid?
  end

  # The routes after the operation, in main's order but for an added one, which goes in by hostname: an edit that
  # changes nothing leaves them as main has them.
  def new_routes
    main = Array(tunnel.to_h["routes"])
    changed = { "hostname" => hostname, "vm" => vm, "port" => port.to_i, "scheme" => scheme }
    case operation
    when "remove" then main.reject { _1["hostname"] == hostname }
    when "edit" then main.map { _1["hostname"] == hostname ? changed : _1 }
    else (main + [ changed ]).sort_by { _1["hostname"] }
    end
  end
end
