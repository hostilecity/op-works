require "ipaddr"

# Tenants' settings from config/console.yml (ACCESS-SEGMENTS, ADR 0021): per posture, the /20 its tenants' /28s come
# from, its VLAN IDs, OPNsense's parent interface and the ESXi vSwitch; and the platform tenant, protected's existing
# /24. Checked at boot (config/initializers/projects.rb), so a bad range fails the deploy, not a tenant's change.
module Tenants
  POSTURES = %w[public protected private].freeze
  POOL_PREFIX = 20
  SUBNET_PREFIX = 28
  # A /28's addresses: the network, OPNsense's gateway (the first usable), 13 for VMs, and broadcast.
  VM_ADDRESSES = 13

  Posture = Data.define(:name, :pool, :vlans, :parent, :vswitch) do
    def subnets = (0...(2**(SUBNET_PREFIX - pool.prefix))).map { |i| IPAddr.new(pool.to_i + (i * 16), Socket::AF_INET).mask(SUBNET_PREFIX) }
  end

  Platform = Data.define(:project, :posture, :subnet, :interface)

  module_function

  def settings = Rails.configuration.x.console.fetch(:tenants)

  def postures
    settings.fetch(:postures).to_h { |name, s| [ name.to_s, posture(name.to_s, s) ] }
  end

  def posture_for(name) = postures.fetch(name.to_s) { raise ArgumentError, "#{name} isn't a posture: #{POSTURES.join(', ')}" }

  def platform
    p = settings.fetch(:platform)
    Platform.new(project: p.fetch(:project).to_s, posture: p.fetch(:posture).to_s, subnet: IPAddr.new(p.fetch(:subnet).to_s), interface: p.fetch(:interface).to_s)
  end

  # The /28's gateway (OPNsense's address on it) and the range Kea hands out.
  def gateway(subnet) = IPAddr.new(subnet.to_i + 1, Socket::AF_INET)

  def pool_range(subnet) = [ IPAddr.new(subnet.to_i + 2, Socket::AF_INET), IPAddr.new(subnet.to_i + 1 + VM_ADDRESSES, Socket::AF_INET) ]

  def cidr(addr, prefix = SUBNET_PREFIX) = "#{addr}/#{prefix}"

  # Project names become t_<name> in OPNsense descriptions and ESXi port group names: short, lower case, and unique once
  # a dash becomes an underscore.
  PROJECT_NAME = /\A[a-z][a-z0-9-]{0,23}\z/

  def reserved
    r = settings.fetch(:reserved, {})
    { subnets: Array(r[:subnets]).map { IPAddr.new(_1.to_s) }, vlans: Array(r[:vlans]).map { Integer(_1.to_s, 10) } }
  end

  def check!
    found = postures
    raise ArgumentError, "config/console.yml tenants.postures: exactly #{POSTURES.join(', ')}" unless found.keys.sort == POSTURES.sort

    found.values.combination(2).each do |a, b|
      raise ArgumentError, "tenants: #{a.name}'s and #{b.name}'s pools overlap" if a.pool.include?(b.pool) || b.pool.include?(a.pool)
      raise ArgumentError, "tenants: #{a.name}'s and #{b.name}'s VLAN IDs overlap" if a.vlans.cover?(b.vlans.first) || b.vlans.cover?(a.vlans.first)
    end
    plat = platform
    raise ArgumentError, "tenants.platform: #{plat.project} isn't a project in config/console.yml" unless Projects.vm.include?(plat.project)
    raise ArgumentError, "tenants.platform: #{plat.posture} isn't a posture" unless POSTURES.include?(plat.posture)
    raise ArgumentError, "tenants.platform.subnet: an IPv4 /24" unless plat.subnet.ipv4? && plat.subnet.prefix == 24
    held = reserved
    found.each_value do |p|
      raise ArgumentError, "tenants: #{p.name}'s pool takes in the platform's #{plat.subnet}/24" if p.pool.include?(plat.subnet)
      held[:subnets].each { raise ArgumentError, "tenants: #{p.name}'s pool takes in reserved #{_1}/#{_1.prefix}" if p.pool.include?(_1) || _1.include?(p.pool) }
      held[:vlans].each { raise ArgumentError, "tenants: #{p.name}'s VLAN IDs take in reserved VLAN #{_1}" if p.vlans.cover?(_1) }
    end
    names = Projects.vm.map { _1.tr("-", "_") }
    bad = Projects.vm.reject { _1.match?(PROJECT_NAME) }
    raise ArgumentError, "config/console.yml projects: #{bad.join(', ')}: lower case letters, digits and -, 24 at most" if bad.any?
    raise ArgumentError, "config/console.yml projects: two names become one tenant name once - is _" if names.uniq.size != names.size
    true
  end

  def posture(name, s)
    pool = IPAddr.new(s.fetch(:pool).to_s)
    raise ArgumentError, "tenants.#{name}.pool: an IPv4 /#{POOL_PREFIX}" unless s.fetch(:pool).to_s.end_with?("/#{POOL_PREFIX}") && pool.ipv4?
    raise ArgumentError, "tenants.#{name}.pool: #{s.fetch(:pool)} isn't on a /#{POOL_PREFIX} boundary (#{pool}/#{POOL_PREFIX})" unless s.fetch(:pool).to_s.split("/").first == pool.to_s

    first, last = s.fetch(:vlans).to_s.split("-", 2).map { Integer(_1, 10, exception: false) }
    raise ArgumentError, "tenants.#{name}.vlans: first-last, within 2-4094" unless first && last && first.between?(2, 4094) && last.between?(first, 4094)

    parent, vswitch = s.fetch(:parent).to_s, s.fetch(:vswitch).to_s
    raise ArgumentError, "tenants.#{name}.parent: an OPNsense device such as igb1" unless parent.match?(/\A[a-z][a-z0-9]{1,15}\z/)
    raise ArgumentError, "tenants.#{name}.vswitch: an ESXi vSwitch name" unless vswitch.match?(/\A[A-Za-z0-9_-]{1,32}\z/)

    Posture.new(name:, pool:, vlans: first..last, parent:, vswitch:)
  rescue ArgumentError, KeyError, IPAddr::Error => e
    raise ArgumentError, e.message.start_with?("tenants") ? e.message : "config/console.yml tenants.#{name}: #{e.message}"
  end
end
