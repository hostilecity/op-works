# A tenant's Access tab (PROJECT-PAGES, TENANT-RENAME; mockup tenant-access.html): read-only, from main's access files
# in the network project, as AccessRequest#current reads one VM's (the last merged access change of each file). Grants change on the
# VM they're about, from its Access tab.
#
# In: each port the tenant's VMs expose and who may reach it. Out: other tenants' VMs whose grants name this tenant (a
# new one) or one of its VMs still on a legacy /24 as a source; and the tenant's outbound aliases (egress).
class TenantAccess
  # One port a VM of the tenant exposes: the exposure's name, its ports and protocol, and the grants on it.
  Inbound = Data.define(:instance, :exposure, :ports, :protocol, :grants)
  # A grant on another tenant's VM that names this tenant or one of its VMs (instance: that other VM), or an alias the
  # tenant may reach (instance: the VM whose file holds it). change: the change that last wrote that file.
  Outbound = Data.define(:instance, :name, :exposure, :ports, :protocol, :grant, :egress, :change)

  attr_reader :tenant

  # tenant: the Tenant. A grant names a new tenant as a source by its key; a legacy tenant is never one.
  def initialize(tenant:, instances:)
    @tenant = tenant
    @instances = instances
  end

  def inbound
    @inbound ||= @instances.flat_map do |vm|
      state = states.dig(vm.name, :state) or next []
      state["exposures"].sort.map do |exposure, e|
        Inbound.new(instance: vm, exposure:, ports: Array(e["ports"]).join(", "), protocol: e["protocol"].to_s.downcase,
                    grants: state["grants"].select { _1["exposure"] == exposure })
      end
    end
  end

  def outbound_grants
    @outbound_grants ||= begin
      names = @instances.map(&:name)
      others = Instance.current.where.not(name: names).index_by(&:name)
      states.sort.flat_map do |name, held|
        next [] if names.include?(name)

        held[:state]["grants"].select { (_1["from"] == "tenant" && !tenant.legacy? && _1["source"] == tenant.key) || (_1["from"] == "instance" && names.include?(_1["source"])) }.map do |grant|
          e = held[:state]["exposures"].fetch(grant["exposure"], {})
          Outbound.new(instance: others[name], name:, exposure: grant["exposure"], ports: Array(e["ports"]).join(", "), protocol: e["protocol"].to_s.downcase,
                       grant:, egress: nil, change: held[:change])
        end
      end
    end
  end

  def egress
    @egress ||= @instances.flat_map do |vm|
      held = states[vm.name] or next []
      held[:state]["egress"].map do |e|
        Outbound.new(instance: vm, name: vm.name, exposure: nil, ports: e["ports"].to_s, protocol: e["protocol"].to_s.downcase, grant: nil, egress: e, change: held[:change])
      end
    end
  end

  def grants_in = inbound.sum { _1.grants.size }

  def grants_out = outbound_grants.size + egress.size

  private

  # Each VM's access file as main has it, by VM name: its state and the change that wrote it, the newest merged change of
  # each file, read in one query. A file the last change deleted has none.
  def states
    latest = ChangeRequest.select("DISTINCT ON (target_path) change_requests.*").where(kind: "access").where.not(merged_at: nil)
                          .order(:target_path, merged_at: :desc, id: :desc)
    @states ||= latest.each_with_object({}) do |change, held|
      state = change.files.first["access"]&.fetch("state")
      held[change.instance_name] = { state:, change: } if state
    end
  end
end
