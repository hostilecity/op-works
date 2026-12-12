# A tenant (ACCESS-SEGMENTS, FR-6.7, ADR 0021): a project with its own VLAN, /28 and posture. VMs in it reach each
# other; everything else crosses OPNsense. The row is made when the tenant's change request opens, holding its VLAN
# and /28 (state creating), and is removed if that change is closed unmerged. A project with no row is legacy.
class Tenant < ApplicationRecord
  STATES = %w[creating awaiting_assignment ready deleting].freeze

  belongs_to :change_request, optional: true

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
end
