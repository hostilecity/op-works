# Add a rail to a tenant that is there (RAILS-ADD-DROP, ADR 0026 section 8; mockup rails-add.html): the two changes that make a
# tenant, for one rail. The first makes its network and names it in the tenant's root, which must plan no changes. The worker
# assigns its interface, and the second adds its rules, with the ports already exposed that it opens, each listed.
class RailAddition
  include ActiveModel::Model

  attr_reader :tenant, :posture

  validate :addable

  def initialize(tenant:, posture: nil)
    @tenant = tenant
    @posture = posture.to_s.presence
    super()
  end

  # Those it doesn't have.
  def choices = Tenants::POSTURES - tenant.postures

  # Why none can be added now, in the button's place, or nil.
  def refusal
    return @refusal if defined?(@refusal)

    @refusal = if tenant.stuck_rails.any? then "Finish the #{tenant.stuck_rails.first.posture} rail first"
    elsif !tenant.ready? || !tenant.root_written? then "Finish setting up #{tenant.name} first"
    else TenantRequest.short_refusal
    end
  end

  # What a rail of this posture opens as soon as it is ready: [[ from which, the instance, its ports ]].
  def opens(posture)
    postures = tenant.postures + [ posture ]
    instances = Tenant.placed_among(Instance.current.where(tenant: tenant.placement_keys).order(:name)).group_by { tenant.rail_of(_1)&.posture }
    TenantRail.between(postures).select { _1.include?(posture) }.flat_map do |front, behind|
      PortExposure.where(instance: instances.fetch(behind, [])).includes(:instance).group_by(&:instance).map { |instance, ports| [ front, instance.name, ports.map(&:ports).flatten.map { _1.tr(":", "-") } ] }
    end
  end

  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      rail = tenant.add_rail!(posture)
      files = [ { "tenants" => { "tenant" => tenant.key, "step" => "create", "rail" => rail.key, "entries" => Tenant.file_entries } },
                *Generated::TenantRoot.rails_entry(tenant:, bucket: Integration.for("state_bucket").settings.fetch("bucket")) ]
      change = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "tenant", title: "Add a #{posture} rail to #{tenant.name}", actor:, files:,
                                      audit: { "tenant" => tenant.key, "posture" => posture, "vlan" => rail.vlan_id, "subnet" => rail.cidr })
      tenant.write_rail!(rail, change_request_id: change.id)
      change
    end
  rescue ArgumentError => e # the posture's VLAN IDs or /28s are used up
    errors.add(:base, "#{e.message.upcase_first}.")
    nil
  end

  def conflict_message = "Another tenant change was opened just now: open it from Activity, or try again."

  private

  def reset_checks
    remove_instance_variable(:@refusal) if defined?(@refusal)
    tenant.reload
  end

  def addable
    return errors.add(:base, "#{refusal}.") if refusal
    return errors.add(:posture, "Choose a rail.") unless choices.include?(posture)

    TenantRequest.full(posture)&.then { errors.add(:posture, _1) }
  end
end
