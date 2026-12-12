# A tenant (ACCESS-SEGMENTS, FR-6.7, ADR 0021): a project with its own VLAN, /28 and posture. VMs in it reach each
# other; everything else crosses OPNsense. The row is made when the tenant's change request opens, holding its VLAN
# and /28 (state creating), and is removed if that change is closed unmerged. A project with no row is legacy.
class Tenant < ApplicationRecord
  STATES = %w[creating awaiting_assignment ready deleting].freeze

  belongs_to :change_request, optional: true

  validates :project, inclusion: { in: -> { Projects.vm } }, uniqueness: true
  validates :posture, inclusion: { in: Tenants::POSTURES }
  validates :state, inclusion: { in: STATES }

  scope :ordered, -> { order(platform: :desc, project: :asc) }

  # Holds the posture's next free VLAN ID and /28 for project, under the request lock, in a creating row. The caller
  # is inside a transaction (RequestLock.hold), so the row and the change request it belongs to are made together.
  def self.allocate!(project:, posture:)
    RequestLock.take
    raise ArgumentError, "#{project} already has a tenant" if exists?(project:)

    settings = Tenants.posture_for(posture)
    vlan = (settings.vlans.to_a - where(vlan_id: settings.vlans).pluck(:vlan_id)).first or
      raise ArgumentError, "every #{posture} VLAN ID (#{settings.vlans.first}-#{settings.vlans.last}) is taken"
    taken = where(posture:).pluck(:subnet).map(&:to_s).to_set
    subnet = settings.subnets.find { !taken.include?(_1.to_s) } or raise ArgumentError, "#{settings.pool}/#{settings.pool.prefix} has no free /28"
    create!(project:, posture:, vlan_id: vlan, subnet: Tenants.cidr(subnet), state: "creating")
  end

  # The platform tenant's row, from config/console.yml: made on first use, ready from the start.
  def self.platform!
    p = Tenants.platform
    find_by(platform: true) || create!(project: p.project, posture: p.posture, subnet: Tenants.cidr(p.subnet, 24), platform: true, state: "ready")
  rescue ActiveRecord::RecordNotUnique
    find_by!(platform: true)
  end

  # Free VLAN IDs left in each posture's range.
  def self.room
    Tenants.postures.transform_values { |s| s.vlans.count - where(vlan_id: s.vlans).count }
  end

  def network = IPAddr.new(subnet.to_s)

  def gateway = platform? ? nil : Tenants.gateway(network)

  def pool_range = platform? ? nil : Tenants.pool_range(network)

  def cidr = "#{network}/#{subnet.prefix}"

  # OPNsense's description for its interface and the ESXi port group's name.
  def interface_name = "t_#{project.tr('-', '_')}"

  def ready? = state == "ready"
end
