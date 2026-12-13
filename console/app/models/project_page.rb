# A project's page (PROJECT-PAGES, FR-6.7, FR-S.7; mockups project*.html): the project, its tenant (or none: legacy), its
# VMs and where each one's network card is, and what the rail and each tab read. Read-only: requests, moves, grants and
# backups change on their own pages.
class ProjectPage
  TABS = { "vms" => "VMs", "access" => "Access", "activity" => "Activity", "backups" => "Backups" }.freeze
  # The Activity tab's changes and runs, newest first; the rest are on Activity, filtered to the project.
  RECENT = 5

  attr_reader :name, :tenant

  # name: a project in config/console.yml (the caller checks it; Projects.vm).
  def initialize(name)
    raise ArgumentError, "#{name.inspect} isn't a project" unless Projects.vm.include?(name)

    @name = name
    @tenant = Tenant.find_by(project: name)
  end

  def instances = (@instances ||= Instance.current.where(project: name).order(:name).to_a)

  # Its VMs in its tenant, as main has them (Tenant.placed?), with one query for their last merged changes.
  def placed = (@placed ||= tenant ? instances.select { Tenant.placed?(_1, last: last_merged[_1.instance_file]) }.to_set(&:name) : Set.new)

  def placed?(instance) = placed.include?(instance.name)

  # Its VMs not in its tenant, and the legacy /24 each is on (nil when no plan has read it), as MoveRequest.network_of
  # reads it, from the same last merged changes.
  def to_move = instances.reject { placed?(_1) }

  def legacy_network(instance)
    return if placed?(instance)

    (@legacy_networks ||= {})[instance.name] ||= [ ChangeRequest.generated_values(instance, last: last_merged[instance.instance_file])&.fetch("network", nil) || instance.network ]
    @legacy_networks[instance.name].first
  end

  # Addresses used in its /28, as Tenant#vm_count counts them (its VMs placed, and requests and moves not applied yet),
  # from what the page has read.
  def vm_count
    @vm_count ||= (placed.to_a | ChangeRequest.pending.where(project: name, kind: %w[request move]).select(:id, :target_path).map(&:instance_name)).size
  end

  def full? = vm_count >= Tenants::VM_ADDRESSES

  def legacy_networks = to_move.filter_map { legacy_network(_1) }.uniq.sort

  # [status kind, words] for the header: Legacy, Creating, Waiting for you (a change waits for approval, or OPNsense
  # refused the assignment and the owner makes it by hand), Ready or Deleting.
  def state
    return [ :off, "Legacy" ] unless tenant

    case tenant.state
    when "ready" then [ :ok, "Ready" ]
    when "deleting" then [ :warn, "Deleting" ]
    when "awaiting_assignment" then [ :warn, "Waiting for you" ]
    else current_change&.waiting_for_approval? ? [ :warn, "Waiting for you" ] : [ :warn, "Creating" ]
    end
  end

  # The tenant's change in hand: while creating, its second change once proposed, else its first; while deleting, the
  # deletion's; once ready, the change that made it.
  def current_change
    return unless tenant

    case tenant.state
    when "deleting" then tenant.delete_change_request
    when "ready" then tenant.change_request
    else tenant.assign_change_request || tenant.change_request
    end
  end

  # Try again, beside the creating callout: the assignment can run again (its first change applied, none running) and
  # its last run failed.
  def retry_assignment?
    return false unless tenant&.assignable?("assign")

    Run.where(job_type: "tenant_assign", project: name).order(:id).last&.failed? || false
  end

  # Why Request VM is refused here, or nil (ACCESS-SEGMENTS' rule, VmRequest.refusal).
  # A full ready tenant is told from the page's own count (vm_count), not Tenant#full?, which reads each VM again.
  def refusal
    return @refusal if defined?(@refusal)

    @refusal = tenant&.ready? ? (VmRequest::FULL if full?) : VmRequest.refusal(name, tenant)
  end

  # The rail is left out with no tenant, or no VM in it: its signals would all read none.
  def rail? = tenant.present? && placed.any?

  def access = (@access ||= ProjectAccess.new(project: name, instances:))

  # Retired VMs' names too, so their access changes stay in the project's activity.
  def changes = ChangeRequest.for_project(name, Instance.where(project: name).distinct.pluck(:name))

  def recent_changes = (@recent_changes ||= changes.order(id: :desc).limit(RECENT).to_a)

  # Its changes that wait on the owner: approvals, and failed applies to plan again (as the bell lists them).
  def changes_needing_you = (@changes_needing_you ||= changes.waiting.or(changes.plan_again).order(:id).to_a)

  def recent_runs = (@recent_runs ||= Run.where(project: name).order(created_at: :desc, id: :desc).limit(RECENT).to_a)

  # The Backups tab: per VM, its services row (its policy), its latest backup check and its latest restore test.
  Backup = Data.define(:instance, :service, :check, :restore) do
    def policy? = service&.backup_policy? || false
  end

  def backups
    @backups ||= begin
      names = instances.map(&:name)
      services = InstanceService.where(project: name, name: names).index_by(&:name)
      checks = BackupCheck.latest_by_instance("status", projects: [ name ], names:)
      restores = BackupCheck.latest_by_instance("restore_test", projects: [ name ], names:)
      instances.map { Backup.new(instance: _1, service: services[_1.name], check: checks[[ name, _1.name ]], restore: restores[[ name, _1.name ]]) }
    end
  end

  private

  # Each VM's last merged change of its instance file, by path: one query for them all.
  def last_merged
    @last_merged ||= ChangeRequest.merged_newest_first.where(target_path: instances.filter_map(&:instance_file)).to_a.uniq(&:target_path).index_by(&:target_path)
  end
end
