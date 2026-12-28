# What a tenant's rails open to each other (RAILS-CREATE, ADR 0026 section 4): the ports that instances expose, to every
# instance of the rail in front, Public to Protected and Protected to Private. Each is one rule of the tenant's own file
# (Generated::TenantAccessFile's openings), made in a change that lists it: exposing a port (ExposeRequest), or the rules of a
# rail that becomes ready beside others (Tenant#propose_assigned!). A tenant with one rail has none.
class RailOpenings
  attr_reader :tenant

  def initialize(tenant) = @tenant = tenant

  # The rail that reaches this one's exposed ports, or nil. ready: those that count as there.
  def front_of(rail, ready: tenant.ready_rails)
    ready.find { _1.posture == TenantRail::FRONT[rail.posture] } if rail && tenant.several_rails?
  end

  # The openings that an instance's ports have, on main or in the tenant's open change: [opening], each once.
  def self.of(key, vm, port = nil)
    held = TenantAccessRequest.held(key)
    [ held.after, held.main ].compact.flat_map { _1["openings"].to_a }.uniq { _1["id"] }.select { |opening| opening["vm"] == vm && (port.nil? || opening["port"] == port.to_s) }
  end

  # The file entry that opens what these rails bring, once they are ready beside the others: the ports exposed on them to the
  # rail in front, and those of the rail behind to them. None when nothing is exposed, so a tenant being made has none.
  def for_rails(adding)
    there = tenant.ready_rails | adding
    asked = there.flat_map do |rail|
      front = front_of(rail, ready: there) or next []
      next [] unless adding.any? { [ rail.key, front.key ].include?(_1.key) }

      PortExposure.where(instance: instances_on(rail)).includes(:instance).sort_by { [ _1.instance.name, _1.name ] }.map { opening(front, rail, _1.instance, _1) }
    end
    asked.empty? ? [] : [ TenantAccessRequest.new(tenant:).opening(asked) ]
  end

  # One, as TenantAccessRequest#opening takes it.
  def opening(front, rail, instance, port) = { "from" => front.key, "rail" => rail.key, "vm" => instance.name, "host" => instance.dns_name, "port" => port.name, "ports" => port.ports, "protocol" => port.protocol }

  private

  def instances_on(rail)
    Tenant.placed_among(Instance.current.where(tenant: tenant.placement_keys).where.not(dns_name: [ nil, "" ]).order(:name)).select { tenant.rail_of(_1)&.key == rail.key }
  end
end
