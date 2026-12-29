# What is to be allowed before a tunnel can bring its hostname to an app (ONLINE-ONE-CHANGE, SERVICE-REACH): for a tunnel that the change
# installs, what its tenant can't reach yet, as at its install, and for any tunnel on another network than the app, the way to it.
#
# Between tenants that way is an inbound rule of the app's. Between two rails of one it is an opening to the rail in front
# (RailOpenings). Either needs the port exposed: one that isn't yet is exposed with the change, once its rules are applied
# (ChangeOnline#expose_online!), so it is as open as one that was exposed by itself: to the rail in front of the app's too.
class OnlineReach < ServiceReach
  APP = "app".freeze

  # What the row to the app stands for, as a catalog's destination is of the others (ServiceDestination).
  Way = Data.define(:hostname) do
    def optional = false
    def conditions = {}
    def why_for(_family) = "Where #{hostname.presence || 'the hostname'} leads"
  end

  # The port as it is to be exposed, or nil when it is already, or needn't be.
  attr_reader :exposes

  # Whether a tunnel on this rail may reach an app on that one at all: on the same rail, from the one in front of it in its own tenant,
  # or from another tenant whose rails it takes.
  def self.may_reach?(from, app_rail)
    return false unless from && app_rail
    return from.key == app_rail.key || TenantRail::FRONT[app_rail.posture] == from.posture if from.tenant_name == app_rail.tenant_name

    AccessPosture.new(tenant: Tenant.by_key(app_rail.tenant_name), rail: app_rail).source_refusal("tenant", source_tenant: from).nil?
  end

  # tunnel_on: the tunnel's instance. app, app_port, hostname: what it leads to. services: ServiceReach's, for a new tunnel.
  def initialize(tunnel_on:, app:, app_port:, hostname:, catalog:, services: {}, form: nil)
    tenant = Tenant.by_key(tunnel_on.tenant)
    super(tenant:, rail: tenant&.rail_of(tunnel_on), family: tunnel_on.family, catalog:, services:, form:)
    @tunnel_on = tunnel_on
    @app = app
    @app_port = app_port.to_s
    @hostname = hostname
  end

  def rows = (@all_rows ||= super + [ way ].compact)

  def without(row) = row.key == APP ? "Without it the hostname leads nowhere." : super

  def lets_in(row)
    return super unless row.key == APP
    return [ super, ("from its own #{front.posture} rail" if app_exposure.new_record? && front) ].compact.join(" and ") unless row.target["tenant"] == tenant.key

    "On the #{@app_rail.posture} rail, which then takes traffic from the #{rail.posture} one"
  end

  # One tenant's file is written once, with all that is new in it.
  def change_parts
    @exposes = nil
    return [ [], nil ] if adding.empty?

    asked = Hash.new { |held, key| held[key] = { egress: {}, targets: {}, openings: {} } }
    adding.each do |row|
      next lead(row, asked) if row.key == APP

      rule = { "alias" => checked_alias(row), "ports" => row.port, "protocol" => row.protocol, **({ "rail" => rail.posture } if tenant.several_rails?).to_h }
      asked[tenant.key][:egress][rule] = row unless allowed?(rule)
    end
    parts = asked.map { |key, wanted| written(Tenant.by_key(key), wanted) }
    parts.empty? ? [ [], nil ] : [ parts.map(&:first), { "rules" => parts.flat_map(&:last) } ]
  end

  private

  attr_reader :app, :tunnel_on

  def needs_of(row) = row.key == APP ? row.needs : super

  # The way to the app, or nil where there is none to allow: on its own instance or network, and with legacy tenants, whose rules
  # aren't the console's.
  def way
    there = Tenant.by_key(app.tenant)
    return if app == tunnel_on || tenant.nil? || tenant.legacy? || there.nil? || there.legacy?

    @app_rail = there.rail_of(app)
    return if @app_rail.nil? || @app_rail.key == rail.key || !PortExposure.port?(@app_port)

    port = app_exposure
    build = { key: APP, to: app.name, hosts: [ app.dns_name ].compact, port: @app_port, protocol: "TCP", aliases: [], needs: [ [ APP, Way.new(hostname: @hostname) ] ], alias_name: app.name, target: nil, note: nil }
    return Row.new(**build, state: :in_place) if way_there?(there)
    return Row.new(**build, state: :by_hand, note: "#{app.name} has no DNS record yet. Refresh once it has one.") if app.dns_name.blank?

    Row.new(**build, state: :missing, target: { "tenant" => there.key, "vm" => app.name, "port" => port.name, "ports" => port.ports, "protocol" => port.protocol })
  end

  def way_there?(there)
    return reached?(there, app, @app_port) unless there.key == tenant.key

    state = ChangeRequest.tenant_access_state(there.key).to_h
    Array(state["openings"]).any? { |one| one.values_at("from", "vm") == [ rail.key, app.name ] && covers?(Array(state.dig("vms", app.name, "ports", one["port"], "ports")), @app_port) }
  end

  # The port of the app's that covers it, or the one to expose.
  def app_exposure
    @app_exposure ||= begin
      exposed = app.port_exposures.order(:name).to_a
      names = [ ("https" if @app_port == "443"), "port-#{@app_port}", *(2..exposed.size + 2).map { "port-#{@app_port}-#{_1}" } ].compact
      exposed.find { covers?(_1.ports, @app_port) && _1.protocol.split("/").include?("TCP") } || PortExposure.new(instance: app, name: (names - exposed.map(&:name)).first, ports: [ @app_port ], protocol: "TCP")
    end
  end

  # The rail in front of the app's, which reaches what it exposes.
  def front = RailOpenings.new(Tenant.by_key(app.tenant)).front_of(@app_rail)

  # What leads to the app, in its tenant's file.
  def lead(row, asked)
    there, port = Tenant.by_key(row.target["tenant"]), app_exposure
    wanted = asked[there.key]
    opens = there.key == tenant.key ? rail : (front if port.new_record?)
    wanted[:targets][{ "from" => rail.key, "vm" => app.name, "port" => port.name }] = row unless there.key == tenant.key
    wanted[:openings][RailOpenings.new(there).opening(opens, @app_rail, app, port)] = row if opens
    return unless port.new_record?

    @exposes = port.slice("name", "ports", "protocol")
    wanted[:exposing] = { [ app.name, port.name ] => port.spec }
  end

  # One tenant's file with its rules: [the file, the rules as the change records them].
  def written(holder, wanted)
    lists = wanted.slice(:egress, :targets, :openings)
    added = TenantAccessRequest.new(tenant: holder).adding(**lists.transform_values(&:keys), exposing: wanted[:exposing].to_h)
    rows = lists.values.reduce(:merge)
    rules = added.ids.map do |asked, id|
      row = rows.fetch(asked)
      said = row.key == APP ? { "to" => row.to, "from" => asked["from"], **row.target.except("tenant"), **({ "opening" => true } if asked.key?("host")).to_h } : outbound(row, asked)
      { "id" => id, "tenant" => holder.key, **said }
    end
    [ added.file, rules ]
  end
end
