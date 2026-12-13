# A tenant (ACCESS-SEGMENTS, FR-6.7, ADR 0021): a project with its own VLAN, /28 and posture. VMs in it reach each
# other; everything else crosses OPNsense. A project with no row is legacy.
#
# Made by TenantRequest with its first change (change_request), holding its VLAN and /28 (state creating), and removed
# if that change is closed unmerged (release!). Once change 1 is applied (the port group, then the VLAN device), the
# worker assigns its interface in OPNsense (Runs::TenantAssignJob), records the device and identifier, and proposes
# change 2 (assign_change_request), the tenants file with its interface set. If OPNsense refuses the assignment, the
# tenant waits for the owner to make it by hand (awaiting_assignment, with note saying why) and for the worker to verify
# it. Change 2 applied, the tenant is ready.
class Tenant < ApplicationRecord
  STATES = %w[creating awaiting_assignment ready deleting].freeze
  ASSIGN_STEPS = %w[assign verify].freeze

  belongs_to :change_request, optional: true
  belongs_to :assign_change_request, class_name: "ChangeRequest", optional: true
  # The change its deletion is on now (TenantDeletion): step drop, then remove.
  belongs_to :delete_change_request, class_name: "ChangeRequest", optional: true

  validates :project, inclusion: { in: -> { Projects.vm } }, uniqueness: true
  validates :posture, inclusion: { in: Tenants::POSTURES }
  validates :state, inclusion: { in: STATES }
  validates :vlan_id, presence: true

  scope :ordered, -> { order(:project) }

  # Holds the posture's next free VLAN ID and /28 for project, under the request lock, in a creating row. Inside the
  # caller's transaction when there is one (RequestLock.hold), so the row and its change request are made together.
  def self.allocate!(project:, posture:)
    transaction do
      RequestLock.take
      raise ArgumentError, "#{project} already has a tenant" if exists?(project:)

      settings = Tenants.posture_for(posture)
      vlan, subnet = free_in(settings)
      vlan or raise ArgumentError, "every #{posture} VLAN ID (#{settings.vlans.first}-#{settings.vlans.last}) is taken"
      subnet or raise ArgumentError, "#{settings.pool}/#{settings.pool.prefix} has no free /28"
      create!(project:, posture:, vlan_id: vlan, subnet: Tenants.cidr(subnet), state: "creating")
    end
  end

  # The posture's next free VLAN ID and /28 now, without holding them, for Create tenant's "What this creates"
  # (mockup tenant-new.html): [vlan, subnet], or nil when either is used up. allocate! takes them under the lock.
  def self.next_free(posture)
    vlan, subnet = free_in(Tenants.posture_for(posture))
    [ vlan, subnet ] if vlan && subnet
  end

  def self.free_in(settings)
    vlan = (settings.vlans.to_a - where(vlan_id: settings.vlans).pluck(:vlan_id)).first
    taken = pluck(:subnet).to_set { Tenants.cidr(_1, _1.prefix) }
    [ vlan, settings.subnets.find { !taken.include?(Tenants.cidr(_1)) } ]
  end
  private_class_method :free_in

  # The tenants file's entries for every tenant held now: the ones on main, and the one being created. Only one tenant is
  # created at a time (TenantRequest), so no other change's tenant is in them.
  def self.file_entries = Generated::TenantsFile.for(ordered).entries.map(&:stringify_keys)

  # A tenant change closed unmerged (rejected, or failed for good): a tenant it was creating holds nothing on main, so
  # its row goes and its VLAN ID and /28 are free again. A tenant whose interface was assigned stays: OPNsense has it.
  # Either way, a tenant change closed unmerged has its pull request closed on GitHub by a worker run (part 5).
  def self.release!(change)
    return 0 unless change.kind == "tenant" && !change.merged?

    change.close_pull!(actor: Audit::SYSTEM)
    return 0 unless change.tenant_step == "create"

    where(change_request_id: change.id, state: "creating", interface_identifier: nil).destroy_all.size
  end

  # Whether instance's network card is on its project's tenant, as main has it (ADR 0021 section 4): main's instance file
  # names the tenant's port group, as the project's last plan read it (Instance#network), or the change merged since then
  # says so (requested there, or moved by writing the generated file again).
  def self.placed?(instance, last: ChangeRequest.last_merged(instance))
    instance.network == Generated::InstanceFile::TENANT || ChangeRequest.generated_values(instance, last:)&.fetch("network", nil) == Generated::InstanceFile::TENANT
  end

  # Those of instances placed in their tenants, with one query for their last merged changes.
  def self.placed_among(instances)
    instances = instances.to_a
    last = ChangeRequest.merged_newest_first.where(target_path: instances.filter_map(&:instance_file)).to_a.uniq(&:target_path).index_by(&:target_path)
    instances.select { placed?(_1, last: last[_1.instance_file]) }
  end

  # Free VLAN IDs left in each posture's range.
  def self.room
    Tenants.postures.transform_values { |s| s.vlans.count - where(vlan_id: s.vlans).count }
  end

  def audit_label = "Tenant #{project}"

  # The subnet, with its prefix (the cidr column's IPAddr).
  def network = subnet

  def gateway = Tenants.gateway(network)

  def pool_range = Tenants.pool_range(network)

  def cidr = Tenants.cidr(network, network.prefix)

  # OPNsense's description for its interface and the ESXi port group's name: unique, since project names are checked
  # at boot (Tenants.check!).
  def interface_name = "t_#{project.tr('-', '_')}"

  def ready? = state == "ready"

  # Its VMs, as main has them, and those on their way: requests and moves not applied yet, each VM counted once (a
  # change merged but not applied is already on main). At most Tenants::VM_ADDRESSES, the /28's addresses left for VMs.
  def vm_count
    placed = Instance.current.where(project:).select { self.class.placed?(_1) }.map(&:name)
    (placed | ChangeRequest.pending.where(project:, kind: %w[request move]).map(&:instance_name)).size
  end

  def full? = vm_count >= Tenants::VM_ADDRESSES

  # The address OPNsense takes on the tenant's VLAN, with the prefix, as the assignment sets it.
  def gateway_cidr = "#{gateway}/#{Tenants::SUBNET_PREFIX}"

  # The assignment run, its first try or another (Try again: after an error, or once the owner has granted the key's
  # privilege), or its check of an assignment the owner made by hand (verify, with the optN OPNsense gave it). Only
  # after change 1 is applied, for a tenant not ready, and one at a time. Returns the run, or nil when it can't start now.
  # Raises Runs::Refused for an interface that isn't an optN.
  def start_assignment!(actor:, step: "assign", interface: nil)
    raise ArgumentError, "#{step} isn't an assignment step" unless ASSIGN_STEPS.include?(step)

    self.class.transaction do
      lock!
      next nil unless assignable?(step)

      Runs.start!(job_type: "tenant_assign", parameters: { project:, step:, interface: (interface if step == "verify") }.compact, actor:)
    end
  end

  def assignable?(step = "assign")
    return false unless change_request&.applied? && !assigning?

    step == "verify" ? state == "awaiting_assignment" : %w[creating awaiting_assignment].include?(state)
  end

  def assigning? = Run.where(job_type: "tenant_assign", project:, state: %w[queued running]).exists?

  def unassigning? = Run.where(job_type: "tenant_unassign", project:, state: %w[queued running]).exists?

  # Deleting (ACCESS-SEGMENTS part 5; TenantDeletion starts it). Its entry in the tenants file as main has it: the last
  # merged tenant change's, or nil when main never held it.
  def main_entry
    files = ChangeRequest.merged_newest_first.where(kind: "tenant").first&.files
    files&.first&.dig("tenants", "entries")&.find { _1["project"] == project }
  end

  # The next step its deletion takes, by what main and OPNsense still hold: :drop while main sets its interface,
  # :unassign while OPNsense may still have it assigned, :remove while main holds it, then :clear. :retry while its own
  # drop or remove change is merged but not applied (its apply stopped part way): only Plan again on that change goes
  # on, since main already says what OPNsense and ESXi may not have yet (review of #232).
  def deletion_step
    return :retry if delete_change_request&.then { _1.failed? && _1.merged? }

    entry = main_entry
    return :clear unless entry
    return :drop if entry["interface"]

    unassigned_at ? :remove : :unassign
  end

  # Takes the next step of its deletion, in the caller's transaction: proposes the drop or remove change, starts the
  # unassignment run, or, with nothing left on main, closes its changes' open pull requests and goes. Returns the change
  # or run, or :cleared.
  def advance_deletion!(actor:)
    raise ArgumentError, "#{project} isn't being deleted" unless state == "deleting"

    case deletion_step
    when :drop then propose_deletion!(actor:, step: "drop", title: "Tenant #{project}: remove its rules from #{main_entry['interface']}")
    when :unassign then Runs.start!(job_type: "tenant_unassign", parameters: { project:, step: "unassign" }, actor:)
    when :remove then propose_deletion!(actor:, step: "remove", title: "Delete tenant #{project}: its VLAN device and port group")
    when :clear then clear!(actor:)
    else raise ArgumentError, "change ##{delete_change_request_id} is merged but not applied: Plan again it"
    end
  end

  # Its interface is gone from OPNsense (the unassignment run, or the owner's hand step it checked).
  def unassigned! = update!(unassigned_at: Time.current, interface_identifier: nil, note: nil)

  # OPNsense refused the assignment: the owner makes it by hand, as the project's page shows, and the worker verifies it.
  def await_assignment!(note) = update!(state: "awaiting_assignment", note: note.to_s.first(1000))

  # The worker assigned the interface, or verified the owner's: what OPNsense named it. note: what the worker couldn't
  # check, kept once the tenant is ready.
  def assigned!(device:, identifier:, note: nil) = update!(state: "creating", vlan_device: device, interface_identifier: identifier, note:)

  # The tenants file for a deletion step: every other tenant as it is, and this one without its interface (drop) or
  # left out (remove).
  def deletion_entries(step)
    others = Generated::TenantsFile.for(self.class.where.not(id:).ordered).entries
    own = Generated::TenantsFile.for([ self ]).entries.first.merge(interface: nil)
    (step == "drop" ? (others + [ own ]).sort_by { _1[:project] } : others).map(&:stringify_keys)
  end

  # Change 2 (ADR 0021 section 5): the tenants file with this tenant's interface set, which adds its Kea subnet, alias
  # and rules. Proposed once: again only when the last one was closed unmerged. Returns the change.
  def propose_assigned!(actor:)
    raise ArgumentError, "#{project}'s interface isn't assigned yet" if interface_identifier.blank?

    self.class.transaction do
      lock!
      next assign_change_request if assign_change_request&.then { _1.pending? || _1.applied? }

      change = ChangeRequest.propose!(project: Projects::NETWORK, kind: "tenant", title: "Tenant #{project}: rules on #{interface_identifier}", actor:,
                                      files: [ { "tenants" => { "project" => project, "step" => "assign", "entries" => self.class.file_entries } } ],
                                      audit: { "tenant" => project, "interface" => interface_identifier })
      update!(assign_change_request: change)
      change
    end
  end

  private

  def propose_deletion!(actor:, step:, title:)
    change = ChangeRequest.propose!(project: Projects::NETWORK, kind: "tenant", title:, actor:,
                                    files: [ { "tenants" => { "project" => project, "step" => step, "entries" => deletion_entries(step) } } ],
                                    audit: { "tenant" => project, "step" => step })
    update!(delete_change_request: change)
    change
  end

  # Nothing of it left on main: its changes' pull requests still open on GitHub are closed, and the row goes.
  def clear!(actor:)
    [ change_request, assign_change_request, delete_change_request ].compact.uniq.each { _1.close_pull!(actor:) }
    Audit.record(actor:, action: Audit::Actions::TENANT_DELETED, target: self, changes: { "vlan" => vlan_id, "subnet" => cidr })
    destroy!
    :cleared
  end
end
