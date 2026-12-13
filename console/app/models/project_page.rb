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

  # Its VMs in its tenant, as main has them.
  def placed = (@placed ||= tenant ? Tenant.placed_among(instances).to_set(&:name) : Set.new)

  def placed?(instance) = placed.include?(instance.name)

  # Its VMs not in its tenant, and the legacy /24 each is on (nil when no plan has read it).
  def to_move = instances.reject { placed?(_1) }

  def legacy_network(instance) = (MoveRequest.network_of(instance) unless placed?(instance))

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

  # Why Request VM is refused here, or nil (ACCESS-SEGMENTS' rule, VmRequest.refusal).
  def refusal = (defined?(@refusal) ? @refusal : (@refusal = VmRequest.refusal(name, tenant)))

  # The rail is left out with no tenant, or no VM in it: its signals would all read none.
  def rail? = tenant.present? && placed.any?

  def access = (@access ||= ProjectAccess.new(project: name, instances:))

  def changes = ChangeRequest.for_project(name, instances.map(&:name))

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
end
