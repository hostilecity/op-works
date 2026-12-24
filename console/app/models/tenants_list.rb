# The Tenants list (TENANTS-LIST-V2, FR-S.7, FR-S.6; mockup tenants-v2.html): a row per tenant with its places, what its
# instances reserve, its public addresses and the one status that matters most. Read for all of them at once, from what
# the console has recorded: nothing is asked of anything else, and the number of queries doesn't grow with the tenants.
class TenantsList
  # A place in a tenant's /28. state: :on, :off, :unread (its power isn't known) or :coming (requested, or moving here).
  Place = Data.define(:name, :state)
  # kind: :bad, :wait, :warn, :run, :ok or :idle. label: what it is; detail: whose. target: where it is acted on, when that
  # isn't the tenant's page: a change, :changes, :assign, :delete or :root (the tenant's page's), or an instance with its signal.
  Status = Data.define(:kind, :label, :detail, :target) do
    def initialize(detail: nil, target: nil, **rest) = super

    # What Needs attention shows.
    def needs_you? = %i[bad wait warn].include?(kind)
  end
  # networks: a legacy tenant's instances' legacy /24s. addresses: public hostnames, by name.
  Row = Data.define(:tenant, :instances, :places, :networks, :addresses, :status) do
    delegate :name, :key, :legacy?, to: :tenant

    def posture = tenant.posture

    # Those that show a name: its places', or a legacy tenant's instances.
    def names = places.map(&:name)

    def count(state) = places.count { _1.state == state }

    def free = Tenants::VM_ADDRESSES - places.size

    # The sum of what is known, nil when nothing is.
    def reserved(column) = instances.filter_map(&column).then { _1.sum if _1.any? }

    # Whether q is part of the tenant's name, an instance's name or address, or an address of the tenant's.
    def matches?(q)
      own = [ tenant.label, (tenant.cidr unless legacy?), *networks.map { Tenants.legacy_subnet(_1) }, *names, *addresses ]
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

  # A step of the tenant's own that goes on only once the owner takes it, as its page offers it. The bell and the Overview
  # have it too (NeedsYouHelper).
  def self.by_hand(tenant)
    if tenant.state == "awaiting_assignment" then ([ "Assign its interface", :assign ] unless tenant.assigning?)
    elsif tenant.unassign_by_hand? then [ "Unassign its interface", :delete ]
    elsif tenant.deletion_stopped? then [ "Continue deleting it", :delete ]
    elsif tenant.creation_stopped? then [ "Its setup stopped: clear it", :delete ]
    end
  end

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
    Row.new(tenant:, instances: own.map(&:instance), places:, networks:, addresses: addresses.fetch(tenant.key, []).uniq.sort, status: status(tenant, own, places))
  end

  # As Tenant#vm_count has them, each once: the instances on its network, those a legacy tenant of its name still holds
  # there included, and the ones on their way.
  def places_in(tenant)
    here = tenant.placement_keys.flat_map { @by_tenant.fetch(_1, []) }.map(&:instance).select { placed.include?(_1.id) }
    here += @by_tenant.fetch(tenant.key, []).map(&:instance) - here # in its root, its network not read yet
    coming = arrivals.values_at(*tenant.placement_keys).compact.flatten.uniq - here.map(&:name)
    here.map { place(_1) } + coming.map { Place.new(name: _1, state: :coming) }
  end

  def place(instance) = Place.new(name: instance.name, state: { "on" => :on, "off" => :off, "suspended" => :off }.fetch(instance.power_state, :unread))

  def last_merged = (@last_merged ||= ChangeRequest.merged_newest_first.where(target_path: @instances.filter_map(&:instance_file)).to_a.uniq(&:target_path).index_by(&:target_path))

  def placed = (@placed ||= @instances.select { Tenant.placed?(_1, last: last_merged[_1.instance_file]) }.to_set(&:id))

  def legacy_network(instance)
    return if placed.include?(instance.id)

    (ChangeRequest.generated_values(instance, last: last_merged[instance.instance_file])&.fetch("network", nil) || instance.network).presence_in(Tenants::POSTURES)
  end

  def arrivals = (@arrivals ||= ChangeRequest.pending.where(kind: %w[request move]).order(:id).group_by(&:root).transform_values { |changes| changes.map(&:instance_name) })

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
    return Status.new(kind: :bad, label: stopped.one? ? "Change didn't finish" : "#{stopped.size} changes didn't finish", detail: first_of(stopped.map { _1.title.now }), target: one_or_all(stopped.map(&:change))) if stopped.any?

    return Status.new(kind: :bad, label: "Setting up stopped", detail: "Try its interface again", target: :assign) if tenant.assignment_failed?

    of_instances(rows, :fail, :bad)
  end

  def waiting(tenant)
    changes = waiting_changes.fetch(tenant.key, [])
    return Status.new(kind: :wait, label: changes.one? ? "Approve a change" : "Approve #{changes.size} changes", detail: first_of(changes.map { ChangeTitle.new(_1).now }), target: one_or_all(changes)) if changes.any?

    step, target = self.class.by_hand(tenant)
    Status.new(kind: :wait, label: "Waiting for you", detail: step, target:) if step
  end

  def under_way(tenant)
    return Status.new(kind: :run, label: "Setting up") if %w[creating awaiting_assignment].include?(tenant.state) || (tenant.ready? && !tenant.legacy? && !tenant.root_written? && !tenant.unprepared?)

    Status.new(kind: :run, label: "Deleting") if tenant.state == "deleting"
  end

  def warned(tenant, rows, places)
    return Status.new(kind: :warn, label: "Not ready yet", detail: "Prepare it for instances", target: :root) if tenant.unprepared?

    found = of_instances(rows, :warn, :warn) || stale(rows) and return found
    left = Tenants::VM_ADDRESSES - places.size
    return if tenant.legacy? || left > NEARLY_FULL

    left.positive? ? Status.new(kind: :warn, label: "Nearly full", detail: "#{left} #{'place'.pluralize(left)} left") : Status.new(kind: :warn, label: "Full", detail: "No places left")
  end

  # Its plans no longer read it, so nothing above is known to be so now.
  def stale(rows)
    old = rows.map(&:instance).select { _1.observed_at&.before?(STALE_AFTER.ago) }
    return if old.empty?

    Status.new(kind: :warn, label: "Last read #{old.map(&:observed_at).min.then { ((Time.current - _1) / 1.day).floor }} days ago", detail: first_of(old.map(&:name)))
  end

  def calm(tenant, rows)
    return tenant.legacy? ? Status.new(kind: :idle, label: "Empty", detail: "It can be deleted") : Status.new(kind: :ok, label: "Ready") if rows.empty?

    unread = rows.map(&:instance).select { _1.observed_at.nil? }
    return Status.new(kind: :idle, label: "Not read yet", detail: first_of(unread.map(&:name))) if unread.any?

    rows.all?(&:stopped?) ? Status.new(kind: :idle, label: "All off") : Status.new(kind: :ok, label: "Healthy")
  end

  # The first instance with a signal, or a state, at level, and how many more have one. Of one that no plan has read, only
  # what its checks found.
  def of_instances(rows, level, kind)
    found = rows.filter_map do |row|
      read = row.instance.observed_at.present?
      signal = row.chips.find { _1.level == level && (read || _1.label != "Configuration") }
      [ row.instance, signal&.words || row.state.last, signal ] if signal || (read && row.state.first == level && !row.stopped?)
    end
    return if found.empty?

    instance, words, signal = found.first
    Status.new(kind:, label: words, detail: first_of(found.map { _1.first.name }), target: [ instance, signal ])
  end

  def first_of(all) = all.many? ? "#{all.first} and #{all.size - 1} more" : all.first

  def one_or_all(changes) = changes.one? ? changes.first : :changes

  def waiting_changes = (@waiting_changes ||= by_tenant(ChangeRequest.waiting.order(:id).map { ChangePage.new(_1) }).transform_values { |pages| pages.map(&:change) })

  def stopped_changes = (@stopped_changes ||= by_tenant(ChangePage.needing_attention))

  # A change is each tenant's it is about: the one it is in, those whose roots it changes, and the one it moves from.
  def by_tenant(pages)
    keys = @tenants.to_set(&:key)
    pages.each_with_object({}) { |page, all| ([ page.tenant, page.change.source_root ] + page.change.roots).uniq.each { |key| (all[key] ||= []) << page if keys.include?(key) } }
  end
end
