# The Tenants list (TENANTS-LIST-V2, FR-S.7, FR-S.6; mockup tenants-v2.html): a row per tenant with its places, what its
# instances reserve, its public addresses and the one status that matters most. Read for all of them at once, from what
# the console has recorded: nothing is asked of anything else, and the number of queries doesn't grow with the tenants.
class TenantsList
  # A place in a tenant's /28. state: :on, :off, :unread (its power isn't known) or :coming (requested, or moving here).
  # rail: of a tenant with several (ADR 0026), the posture of the one it is on, or nil while that isn't known.
  Place = Data.define(:name, :state, :rail) do
    def initialize(rail: nil, **rest) = super
  end
  # status: a RowStatus. Its target may be :changes, :assign, :delete or :root, of the tenant's own page.
  # volumes_gb: what its volumes take, or nil without one. networks: a legacy tenant's instances' legacy /24s. addresses: public hostnames, by name.
  Row = Data.define(:tenant, :instances, :volumes_gb, :places, :networks, :addresses, :status) do
    delegate :name, :key, :legacy?, :postures, to: :tenant

    # The first of its rails', of a tenant with several.
    def posture = tenant.posture

    # The places of each rail that is ready, each its own.
    def by_rail = tenant.all_rails.to_h { |rail| [ rail, tenant.several_rails? ? places.select { _1.rail == rail.posture } : places ] }

    # How many there are in all.
    def room = Tenants::VM_ADDRESSES * (tenant.several_rails? ? tenant.all_rails.size : 1)

    # Those that show a name: its places', or a legacy tenant's instances.
    def names = places.map(&:name)

    def count(state) = places.count { _1.state == state }

    def free = room - places.size

    # The sum of what is known, nil when nothing is.
    def reserved(column) = [ *instances.filter_map(&column), *(volumes_gb if column == :disk_gb) ].then { _1.sum if _1.any? }

    # Whether q is part of the tenant's name, an instance's name or address, or an address of the tenant's.
    def matches?(q)
      own = [ tenant.label, *(tenant.all_rails.map(&:cidr) unless legacy?), *networks.map { Tenants.legacy_subnet(_1) }, *names, *addresses ]
      (own + instances.flat_map { [ _1.ipv4, _1.dns_name ] }).compact.any? { _1.downcase.include?(q.downcase) }
    end
  end

  # So few left that the next request may not fit.
  NEARLY_FULL = 2
  # Plans read every instance hourly. One not read for this long is no news, as a size isn't.
  STALE_AFTER = SizeSample::STALE_AFTER

  # instance_rows: every current instance's, as Instances shows it (InstancesHelper). services: their InstanceServices.
  def initialize(tenants:, instance_rows:, services:)
    @tenants = tenants
    @by_tenant = instance_rows.sort_by { _1.instance.name }.group_by { _1.instance.tenant }
    @instances = instance_rows.map(&:instance)
    @services = services
  end

  # A step of the tenant's own that goes on only once the owner takes it, as its page offers it: [ words, where, why ]. The
  # bell and the Overview have it too (NeedsYouHelper). why: what comes first, when he can't take it yet; where is :other
  # when that is only another tenant being made or deleted, which goes on without him.
  def self.by_hand(tenant)
    if tenant.state == "awaiting_assignment" then ([ "Assign its interface", :assign ] unless tenant.assigning?)
    elsif tenant.unassign_by_hand? then [ "Unassign its interface", :delete ]
    elsif tenant.deletion_stopped? then deletion_step(tenant, "Continue deleting it")
    elsif tenant.creation_stopped? then deletion_step(tenant, "Its setup stopped: clear it")
    end
  end

  def self.deletion_step(tenant, words)
    deletion = TenantDeletion.new(tenant:)
    waits, why = deletion.waits
    waits ? [ waits, deletion.other_goes_on? ? :other : :delete, why ] : [ words, :delete ]
  end
  private_class_method :deletion_step

  def rows = (@rows ||= @tenants.map { row(_1) })

  def networks = @tenants.reject(&:legacy?).size

  def instances = rows.sum { _1.instances.size }

  # Instances still on a legacy /24, by its network; nil for those whose network no plan has read (OVERVIEW-V2).
  def legacy_places = (@legacy_places ||= @instances.select { Tenants::Roots.legacy?(_1.tenant) && placed.exclude?(_1.id) }.group_by { legacy_network(_1) }.transform_values { |all| all.map { place(_1) } })

  # The one legacy tenant whose instances are still on a legacy /24, by its network; none for one that several share.
  def legacy_tenants
    keys = @instances.select { Tenants::Roots.legacy?(_1.tenant) && placed.exclude?(_1.id) }.group_by { legacy_network(_1) }.transform_values { |all| all.map(&:tenant).uniq }
    keys.select { |_, all| all.one? }.transform_values(&:first)
  end

  private

  def row(tenant)
    own = @by_tenant.fetch(tenant.key, [])
    places = tenant.legacy? ? own.map { place(_1.instance) } : places_in(tenant)
    networks = tenant.legacy? ? own.filter_map { legacy_network(_1.instance) }.uniq.sort : []
    Row.new(tenant:, instances: own.map(&:instance), volumes_gb: volumes_gb[tenant.key], places:, networks:, addresses: addresses.fetch(tenant.key, []).uniq.sort, status: status(tenant, own, places))
  end

  def volumes_gb = (@volumes_gb ||= Volume.reserved(Volume.current, :tenant).group_by { |(tenant, _), _| tenant }.transform_values { |all| all.sum { |_, gb| gb.to_i } })

  # As Tenant#vm_count has them, each once: the instances on its network, those a legacy tenant of its name still holds
  # there included, and the ones on their way.
  def places_in(tenant)
    here = tenant.placement_keys.flat_map { @by_tenant.fetch(_1, []) }.map(&:instance).select { placed.include?(_1.id) }
    here += @by_tenant.fetch(tenant.key, []).map(&:instance) - here # in its root, its network not read yet
    coming = arrivals.values_at(*tenant.placement_keys).compact.flatten.uniq - here.map(&:name)
    here.map { place(_1, tenant) } + coming.map { Place.new(name: _1, state: :coming, rail: tenant.rail_for(arriving_on[[ tenant.key, _1 ]])&.posture) }
  end

  def place(instance, tenant = nil) = Place.new(rail: (tenant.rail_of(instance)&.posture if tenant), name: instance.name, state: { "on" => :on, "off" => :off, "suspended" => :off }.fetch(instance.power_state, :unread))

  def last_merged = (@last_merged ||= ChangeRequest.merged_newest_first.where(target_path: @instances.filter_map(&:instance_file)).to_a.uniq(&:target_path).index_by(&:target_path))

  def placed = (@placed ||= @instances.select { Tenant.placed?(_1, last: last_merged[_1.instance_file]) }.to_set(&:id))

  def legacy_network(instance)
    return if placed.include?(instance.id)

    (ChangeRequest.generated_values(instance, last: last_merged[instance.instance_file])&.fetch("network", nil) || instance.network).presence_in(Tenants::POSTURES)
  end

  def arrivals = (@arrivals ||= ChangeRequest.pending.where(kind: %w[request move]).order(:id).group_by(&:root).transform_values { |changes| changes.map(&:instance_name) })

  # The rail that each on its way is for.
  def arriving_on = (@arriving_on ||= ChangeRequest.pending.where(kind: %w[request move]).to_h { [ [ _1.root, _1.instance_name ], _1.rail ] })

  # Each tenant's public hostnames: a tunnel's go to the tenant of the instance they lead to.
  def addresses
    @addresses ||= begin
      tenant_of = @instances.to_h { [ _1.name, _1.tenant ] }
      @services.select { _1.state == "generated" }.each_with_object(Hash.new { |all, key| all[key] = [] }) do |row, all|
        HostnameUse.targets(row).each { |hostname, instance| all[tenant_of.fetch(instance, row.tenant)] << hostname }
      end
    end
  end

  # The one status, by what is most pressing. An instance that is off isn't one: its place says so.
  def status(tenant, rows, places)
    failed(tenant, rows) || waiting(tenant) || under_way(tenant) || warned(tenant, rows, places) || calm(tenant, rows)
  end

  def failed(tenant, rows)
    stopped = stopped_changes.fetch(tenant.key, [])
    return RowStatus.stopped(stopped, all: :changes) if stopped.any?

    return RowStatus.new(kind: :bad, label: "Setting up stopped", detail: "Try its interface again", target: :assign) if tenant.assignment_failed?

    of_instances(rows, :fail, :bad)
  end

  def waiting(tenant)
    changes = waiting_changes.fetch(tenant.key, [])
    return RowStatus.waiting(changes, all: :changes) if changes.any?

    step, target, why = self.class.by_hand(tenant)
    return RowStatus.new(kind: target == :other ? :run : :warn, label: step, detail: why, target: :delete) if why

    RowStatus.new(kind: :wait, label: "Waiting for you", detail: step, target:) if step
  end

  def under_way(tenant)
    return RowStatus.new(kind: :run, label: "Setting up") if %w[creating awaiting_assignment].include?(tenant.state) || (tenant.ready? && !tenant.legacy? && !tenant.root_written? && !tenant.unprepared?)

    RowStatus.new(kind: :run, label: "Deleting") if tenant.state == "deleting"
  end

  def warned(tenant, rows, places)
    return RowStatus.new(kind: :warn, label: "Not ready yet", detail: "Prepare it for instances", target: :root) if tenant.unprepared?

    found = of_instances(rows, :warn, :warn) || stale(rows) and return found
    return rail_warned(tenant, places) if tenant.several_rails?

    left = Tenants::VM_ADDRESSES - places.size
    return if tenant.legacy? || left > NEARLY_FULL

    left.positive? ? RowStatus.new(kind: :warn, label: "Nearly full", detail: "#{left} #{'place'.pluralize(left)} left") : RowStatus.new(kind: :warn, label: "Full", detail: "No places left")
  end

  # A rail that isn't ready beside others, whose step is the owner's, or one that has little room.
  def rail_warned(tenant, places)
    if (stuck = tenant.stuck_rails.first)
      return RowStatus.new(kind: :run, label: stuck.dropping? ? "Dropping a rail" : "Making a rail ready", detail: stuck.label) if stuck.dropping? ? !RailDrop.new(tenant:, rail: stuck).stopped? : tenant.waiting_rails.exclude?(stuck)
      return RowStatus.new(kind: :warn, label: "Finish dropping a rail", detail: stuck.label, target: :assign) if stuck.dropping?

      return RowStatus.new(kind: :warn, label: "A rail isn't ready", detail: stuck.label, target: :assign)
    end
    rail, left = tenant.all_rails.map { |one| [ one, Tenants::VM_ADDRESSES - places.count { _1.rail == one.posture } ] }.min_by(&:last)
    return if left > NEARLY_FULL

    RowStatus.new(kind: :warn, label: left.positive? ? "Nearly full" : "Full", detail: "#{rail.label}, #{left.positive? ? "#{left} #{'place'.pluralize(left)}" : 'no places'} left")
  end

  # Its plans no longer read it, so nothing above is known to be so now.
  def stale(rows)
    old = rows.map(&:instance).select { _1.observed_at&.before?(STALE_AFTER.ago) }
    return if old.empty?

    RowStatus.unread(old.map(&:observed_at).min, detail: RowStatus.first_of(old.map(&:name)))
  end

  def calm(tenant, rows)
    return tenant.legacy? ? RowStatus.new(kind: :idle, label: "Empty", detail: "It can be deleted") : RowStatus.new(kind: :ok, label: "Ready") if rows.empty?

    unread = rows.map(&:instance).select { _1.observed_at.nil? }
    return RowStatus.new(kind: :idle, label: "Not read yet", detail: RowStatus.first_of(unread.map(&:name))) if unread.any?

    rows.all?(&:stopped?) ? RowStatus.new(kind: :idle, label: "All off") : RowStatus.new(kind: :ok, label: "Healthy")
  end

  # The first instance with something at level, and how many more have.
  def of_instances(rows, level, kind)
    found = rows.filter_map { |row| (words, signal = row.trouble(level)) && [ row.instance, words, signal ] }
    return if found.empty?

    instance, words, signal = found.first
    RowStatus.new(kind:, label: words, detail: RowStatus.first_of(found.map { _1.first.name }), target: [ instance, signal ])
  end

  def waiting_changes = (@waiting_changes ||= by_tenant(ChangeRequest.waiting.order(:id).map { ChangePage.new(_1) }))

  def stopped_changes = (@stopped_changes ||= by_tenant(ChangePage.needing_attention))

  def by_tenant(pages)
    keys = @tenants.to_set(&:key)
    pages.each_with_object({}) { |page, all| page.tenants.each { |key| (all[key] ||= []) << page if keys.include?(key) } }
  end
end
