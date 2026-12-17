# A tenant's page (PROJECT-PAGES, TENANT-RENAME, FR-6.7, FR-S.7; mockups tenant.html, tenant-legacy.html and
# tenant-*.html): the tenant, its VMs and where each one's network card is, and what the rail and each tab read.
# Read-only: requests, moves, grants and backups change on their own pages.
#
# A legacy tenant (ADR 0023 point 2) has no network of its own: its VMs are on the legacy /24s, or, for one whose project
# had an ADR 0021 tenant, on that tenant's network (the new tenant of its name, network_tenant). A new tenant's VMs are
# in its own root, on its VLAN.
class TenantPage
  TABS = { "vms" => "VMs", "access" => "Access", "activity" => "Activity", "backups" => "Backups" }.freeze
  # The Activity tab's changes and runs, newest first; the rest are on Activity, filtered to the tenant.
  RECENT = 5

  attr_reader :tenant

  delegate :name, :key, :legacy?, to: :tenant

  # tenant: a current Tenant (the caller finds it by its path, TenantsController).
  def initialize(tenant)
    raise ArgumentError, "a page needs a tenant" unless tenant.is_a?(Tenant)

    @tenant = tenant
  end

  # The new tenant whose network its VMs may be on: itself, or for a legacy tenant the new tenant of its name, if any.
  def network_tenant = (defined?(@network_tenant) ? @network_tenant : (@network_tenant = tenant.network_tenant))

  def instances = (@instances ||= Instance.current.where(tenant: key).order(:name).to_a)

  # Its VMs on a tenant's network, as main has it (Tenant.placed?), with one query for their last merged changes.
  def placed = (@placed ||= network_tenant ? instances.select { Tenant.placed?(_1, last: last_merged[_1.instance_file]) }.to_set(&:name) : Set.new)

  def placed?(instance) = placed.include?(instance.name)

  # Its VMs not on a tenant's network, and the legacy /24 each is on (nil when no plan has read it), as
  # MoveRequest.network_of reads it, from the same last merged changes.
  def to_move = instances.reject { placed?(_1) }

  def legacy_network(instance)
    return if placed?(instance)

    (@legacy_networks ||= {})[instance.name] ||= [ ChangeRequest.generated_values(instance, last: last_merged[instance.instance_file])&.fetch("network", nil) || instance.network ]
    @legacy_networks[instance.name].first
  end

  # Addresses used in a new tenant's /28 (Tenant#vm_count): its VMs, its legacy namesake's VMs on its network, and
  # requests and moves not applied yet. nil for a legacy tenant, which has no /28.
  def vm_count = legacy? ? nil : (@vm_count ||= tenant.vm_count)

  def full? = !legacy? && vm_count >= Tenants::VM_ADDRESSES

  # A new tenant's legacy namesake's VMs on its network (a tenant TENANT-RENAME mapped): in the namesake's root, yet
  # counted in this tenant's /28 (vm_count) and holding up its deletion. None for a legacy tenant.
  def namesake_vms
    @namesake_vms ||= legacy? ? [] : Tenant.placed_among(Instance.current.where(tenant: Tenants::Roots.key_for(name, legacy: true)).order(:name))
  end

  def legacy_networks = to_move.filter_map { legacy_network(_1) }.uniq.sort

  # [status kind, words] for the header: Legacy, Creating, Waiting for you (a change waits for approval, or OPNsense
  # refused the assignment and the owner makes it by hand), Ready or Deleting.
  def state
    return [ :off, "Legacy" ] if legacy?

    case tenant.state
    when "ready" then [ :ok, "Ready" ]
    when "deleting" then [ :warn, "Deleting" ]
    when "awaiting_assignment" then [ :warn, "Waiting for you" ]
    else current_change&.waiting_for_approval? ? [ :warn, "Waiting for you" ] : [ :warn, "Creating" ]
    end
  end

  # The tenant's change in hand: while creating, its second change once proposed, else its first; while deleting, the
  # deletion's; once ready, the change that made it. None for a legacy tenant.
  def current_change
    return if legacy?

    case tenant.state
    when "deleting" then tenant.delete_change_request
    when "ready" then tenant.change_request
    else tenant.assign_change_request || tenant.change_request
    end
  end

  # Try again, beside the creating callout: the assignment can run again (its first change applied, none running) and
  # its last run failed.
  def retry_assignment?
    return false if legacy? || !tenant.assignable?("assign")

    Run.where(job_type: "tenant_assign", root: key).order(:id).last&.failed? || false
  end

  # Why Request VM is refused here, or nil (VmRequest.refusal). A full ready tenant is told from the page's own count.
  # A legacy tenant offers no Request VM at all, so has no refusal to show.
  def refusal
    return @refusal if defined?(@refusal)

    @refusal = if legacy? then nil
    elsif tenant.ready? && tenant.root_written? then (VmRequest::FULL if full?)
    else VmRequest.refusal(tenant)
    end
  end

  # The rail is a new tenant's, once it has VMs: its signals would all read none before.
  def rail? = !legacy? && instances.any?

  def access = (@access ||= TenantAccess.new(tenant:, instances:))

  # Retired VMs' names too, so their access changes stay in the tenant's activity.
  def changes = ChangeRequest.for_tenant(key, Instance.where(tenant: key).distinct.pluck(:name))

  def recent_changes = (@recent_changes ||= changes.order(id: :desc).limit(RECENT).to_a)

  # Its changes that wait on the owner: approvals, and failed applies to plan again (as the bell lists them).
  def changes_needing_you = (@changes_needing_you ||= changes.waiting.or(changes.plan_again).order(:id).to_a)

  def recent_runs = (@recent_runs ||= Run.listed.where(root: key).order(created_at: :desc, id: :desc).limit(RECENT).to_a)

  # The Backups tab: per VM, its services row (its policy), its latest backup check and its latest restore test.
  Backup = Data.define(:instance, :service, :check, :restore) do
    def policy? = service&.backup_policy? || false
  end

  def backups
    @backups ||= begin
      names = instances.map(&:name)
      services = InstanceService.where(tenant: key, name: names).index_by(&:name)
      checks = BackupCheck.latest_by_instance("status", tenants: [ key ], names:)
      restores = BackupCheck.latest_by_instance("restore_test", tenants: [ key ], names:)
      instances.map { Backup.new(instance: _1, service: services[_1.name], check: checks[[ key, _1.name ]], restore: restores[[ key, _1.name ]]) }
    end
  end

  private

  # Each VM's last merged change of its instance file, by path: one query for them all.
  def last_merged
    @last_merged ||= ChangeRequest.merged_newest_first.where(target_path: instances.filter_map(&:instance_file)).to_a.uniq(&:target_path).index_by(&:target_path)
  end
end
