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
      vlan = (settings.vlans.to_a - where(vlan_id: settings.vlans).pluck(:vlan_id)).first or
        raise ArgumentError, "every #{posture} VLAN ID (#{settings.vlans.first}-#{settings.vlans.last}) is taken"
      taken = pluck(:subnet).to_set { Tenants.cidr(_1, _1.prefix) }
      subnet = settings.subnets.find { !taken.include?(Tenants.cidr(_1)) } or raise ArgumentError, "#{settings.pool}/#{settings.pool.prefix} has no free /28"
      create!(project:, posture:, vlan_id: vlan, subnet: Tenants.cidr(subnet), state: "creating")
    end
  end

  # The tenants file's entries for every tenant held now: the ones on main, and the one being created. Only one tenant is
  # created at a time (TenantRequest), so no other change's tenant is in them.
  def self.file_entries = Generated::TenantsFile.for(ordered).entries.map(&:stringify_keys)

  # A tenant change closed unmerged (rejected, or failed for good): a tenant it was creating holds nothing on main, so
  # its row goes and its VLAN ID and /28 are free again. A tenant whose interface was assigned stays: OPNsense has it.
  def self.release!(change)
    return 0 unless change.kind == "tenant" && change.tenant_step == "create" && !change.merged?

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

  # OPNsense refused the assignment: the owner makes it by hand, as the project's page shows, and the worker verifies it.
  def await_assignment!(note) = update!(state: "awaiting_assignment", note: note.to_s.first(1000))

  # The worker assigned the interface, or verified the owner's: what OPNsense named it. note: what the worker couldn't
  # check, kept once the tenant is ready.
  def assigned!(device:, identifier:, note: nil) = update!(state: "creating", vlan_device: device, interface_identifier: identifier, note:)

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
end
