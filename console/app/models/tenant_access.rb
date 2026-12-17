# What a tenant's rail counts on its Access signal (PROJECT-PAGES, TENANT-RENAME): read-only, from main's access files in
# the network project. The Access tab itself lists rules.
#
# In: the targets of the tenant's own rules (ACCESS-PORTS, its access_tenant_<name>.tf), and the grants in its VMs' own
# access files not migrated yet (ACCESS-POLICIES). Out: its outbound rules (egress), and the rules or grants on other
# tenants' VMs that name this tenant (a new one), or one of its VMs still on a legacy /24, as their source.
class TenantAccess
  attr_reader :tenant

  # tenant: the Tenant. A rule names a new tenant as a source by its key; a legacy tenant is never one.
  def initialize(tenant:, instances:)
    @tenant = tenant
    @instances = instances
  end

  def grants_in = names.sum { states.dig(_1, "grants").to_a.size } + own.to_h["rules"].to_a.sum { _1["targets"].size }

  def grants_out
    old = states.sum do |name, state|
      names.include?(name) ? state["egress"].to_a.size : state["grants"].to_a.count { from_here?(_1["from"], _1["source"]) }
    end
    rules = tenant_files.sum do |key, state|
      next 0 if key == tenant.key

      state["rules"].select { from_here?(_1["from"], _1["source"]) }.sum { _1["targets"].size }
    end
    old + rules + own.to_h["egress"].to_a.size
  end

  private

  def names = (@names ||= @instances.map(&:name))

  def from_here?(from, source) = (from == "tenant" && !tenant.legacy? && source == tenant.key) || (from == "instance" && names.include?(source))

  def own = tenant.legacy? ? nil : tenant_files[tenant.key]

  # Each VM's access file as main has it, by VM name (one query; a file a merged migration deleted since has none).
  def states
    @states ||= begin
      migrated = ChangeRequest.migrated_paths
      latest = ChangeRequest.vm_access.select("DISTINCT ON (target_path) change_requests.*").where.not(merged_at: nil).order(:target_path, merged_at: :desc, id: :desc)
      latest.each_with_object({}) do |change, held|
        next if migrated[change.target_path]&.then { _1 > change.merged_at }

        state = change.files.first["access"]&.fetch("state")
        held[change.instance_name] = state if state
      end
    end
  end

  # Each tenant's file as main has it, by tenant.
  def tenant_files
    @tenant_files ||= ChangeRequest.tenant_access_states_on_main
  end
end
