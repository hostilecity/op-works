require "ipaddr"

# Tenants' settings from config/console.yml (ACCESS-SEGMENTS, ADR 0021): per posture, the /20 its tenants' /28s come
# from, its VLAN IDs, OPNsense's parent interface and the ESXi vSwitch; and the networks and VLANs made by hand
# that none may take in, the legacy /24s among them. Checked at boot (config/initializers/tenants.rb), so a bad range fails the deploy, not a tenant's change.
module Tenants
  POSTURES = %w[public protected private].freeze
  POOL_PREFIX = 20
  SUBNET_PREFIX = 28
  # A /28's addresses: the network, OPNsense's gateway (the first usable), 13 for VMs, and broadcast.
  VM_ADDRESSES = 13

  Posture = Data.define(:name, :pool, :vlans, :parent, :vswitch) do
    def subnets = (0...(2**(SUBNET_PREFIX - pool.prefix))).map { |i| IPAddr.new(pool.to_i + (i * 16), Socket::AF_INET).mask(SUBNET_PREFIX) }
  end

  module_function

  def settings = Rails.configuration.x.console.fetch(:tenants)

  def postures
    settings.fetch(:postures).to_h { |name, s| [ name.to_s, posture(name.to_s, s) ] }
  end

  def posture_for(name) = postures.fetch(name.to_s) { raise ArgumentError, "#{name} isn't a posture: #{POSTURES.join(', ')}" }

  # The /28's gateway (OPNsense's address on it) and the range Kea hands out.
  def gateway(subnet) = IPAddr.new(subnet.to_i + 1, Socket::AF_INET)

  def pool_range(subnet) = [ IPAddr.new(subnet.to_i + 2, Socket::AF_INET), IPAddr.new(subnet.to_i + 1 + VM_ADDRESSES, Socket::AF_INET) ]

  def cidr(addr, prefix = SUBNET_PREFIX) = "#{addr}/#{prefix}"

  def reserved
    r = settings.fetch(:reserved, {})
    { subnets: Array(r[:subnets]).map { IPAddr.new(_1.to_s) }, vlans: Array(r[:vlans]).map { Integer(_1.to_s, 10) } }
  end

  # A legacy network's /24 (PROJECT-PAGES, Tenants' VMs to move): the reserved /24 at the start of the /16 of the
  # posture of its name (10.28.0.0/24 for public), or nil when none is reserved there.
  def legacy_subnet(network)
    sixteen = IPAddr.new("#{posture_for(network).pool}/16")
    reserved[:subnets].find { _1.prefix == 24 && _1.to_i == sixteen.to_i }&.then { cidr(_1, 24) }
  end

  def check!
    found = postures
    raise ArgumentError, "config/console.yml tenants.postures: exactly #{POSTURES.join(', ')}" unless found.keys.sort == POSTURES.sort

    found.values.combination(2).each do |a, b|
      raise ArgumentError, "tenants: #{a.name}'s and #{b.name}'s pools overlap" if a.pool.include?(b.pool) || b.pool.include?(a.pool)
      raise ArgumentError, "tenants: #{a.name}'s and #{b.name}'s VLAN IDs overlap" if a.vlans.cover?(b.vlans.first) || b.vlans.cover?(a.vlans.first)
    end
    held = reserved
    found.each_value do |p|
      held[:subnets].each { raise ArgumentError, "tenants: #{p.name}'s pool takes in reserved #{_1}/#{_1.prefix}" if p.pool.include?(_1) || _1.include?(p.pool) }
      held[:vlans].each { raise ArgumentError, "tenants: #{p.name}'s VLAN IDs take in reserved VLAN #{_1}" if p.vlans.cover?(_1) }
    end
    true
  end

  # TENANT-RENAME (ADR 0023 point 7): tenants are rows now, so console.yml's projects: list is gone, and a leftover one is
  # refused rather than ignored. console_vm names its tenant by key.
  def check_config!(console = Rails.configuration.x.console)
    raise ArgumentError, "config/console.yml projects: is gone: tenants are rows in the tenants table (TENANT-RENAME)" if console.key?(:projects)

    vm = console.fetch(:console_vm, {})
    raise ArgumentError, "config/console.yml console_vm: { tenant: <a tenant's key, legacy/<name> or <name>>, name: <vm> }" unless Roots::KEY.match?(vm[:tenant].to_s) && Generated::InstanceFile::NAME.match?(vm[:name].to_s)

    deleted = Array(console[:deleted_legacy_tenants]).map(&:to_s) - Tenant::LEGACY_NAMES
    raise ArgumentError, "config/console.yml deleted_legacy_tenants: #{deleted.join(', ')} isn't a legacy tenant's name" if deleted.any?

    bad = console.fetch(:imported_instances, {}).keys.map(&:to_s).reject { Roots::KEY.match?(_1) }
    raise ArgumentError, "config/console.yml imported_instances: #{bad.join(', ')} isn't a tenant's key" if bad.any?

    true
  end

  # At boot, once the database has the tenants table's new shape: warns of each current legacy tenant whose root folder
  # isn't in the checkout, never refusing boot. The owner deletes legacy roots through the console
  # (LEGACY-TENANT-DELETE), so a database other than the deployed console's (development's, the suite's, whose rows are
  # made whatever the checkout holds) can have a legacy row current whose root is gone from main; any subset of the
  # legacy roots, none included, boots. Names in config/console.yml's deleted_legacy_tenants aren't warned of.
  # Development and CI only: the image has no tf-config/, so the web and worker containers skip it (the worker's clone
  # is checked again when it plans). repo: the repository's top directory. Returns the missing tenants' names.
  def check_roots!(repo: Rails.root.join(".."), console: Rails.configuration.x.console)
    return [] unless repo.join("tf-config").directory? && renamed?

    deleted = Array(console[:deleted_legacy_tenants]).map(&:to_s)
    missing = Tenant.current.where(legacy: true).where.not(name: deleted).order(:key).reject { repo.join(_1.root).directory? }
    Rails.logger.warn("legacy tenant #{missing.map(&:name).join(', ')} has no root folder in this checkout (#{missing.map(&:root).join(', ')}): deleted on main?") if missing.any?

    missing.map(&:name)
  end

  # At boot, once the database has the tenants table's new shape: it was given its legacy tenants' rows, which the
  # rename's migration makes on an existing database and db/seeds.rb on a new one (db:prepare seeds a database it loads
  # from schema.rb). Not that all four are there or current (LEGACY-TENANT-DELETE): a deleted one keeps its row, marked
  # deleted, and a new database is seeded only with the legacy tenants not deleted (Tenant.legacy_names). So it's
  # refused only while there is a legacy root to seed and no legacy row at all. The server, the worker and a console are
  # checked, not a rake task: db:seed itself boots the app, and so do tasks such as tailwindcss:build that need no rows.
  # tasks: the rake tasks being run.
  def check_rows!(tasks: defined?(Rake.application) ? Rake.application.top_level_tasks : [], repo: Rails.root.join(".."))
    return true if tasks.any? || !renamed?
    if Tenant.legacy_names(repo:).any? && !Tenant.exists?(legacy: true)
      raise ArgumentError, "the tenants table has no legacy tenants: run bin/rails db:seed (TENANT-RENAME)"
    end

    true
  end

  # Whether the database is there and has the tenants table's new shape (TENANT-RENAME's migration run).
  def renamed?
    Tenant.table_exists? && Tenant.column_names.include?("legacy")
  rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::NoDatabaseError
    false # no database yet (an image build, db:create): nothing to check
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
