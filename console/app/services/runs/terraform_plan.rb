module Runs
  # What a project's plan says about its instances (P1-IMPORT), read from `terraform show -json`: each vm module
  # instance in git, what refreshed state holds for it (observed in vSphere), and what the plan would do to it.
  #
  # A vm module called with for_each or count (platform's spike VMs) is one instance per key, named by its key, from
  # state and the plan's changes; the call itself is not an instance (review R76-3).
  class TerraformPlan
    Instance = Data.define(:name, :address, :in_git, :in_state, :planned_action, :power_state, :num_cpus, :memory_mb,
                           :disk_gb, :ipv4, :dns_name, :guest_id, :drift, :fleet_agent)

    VM_MODULE = %r{(?:\A|/)modules/vm\z}
    ADDRESS = /\Amodule\.([^.\[]+)(?:\["([^"\]]+)"\]|\[(\d+)\])?\z/

    def initialize(json) = @plan = json

    def self.parse(text) = new(JSON.parse(text))

    def instances
      addresses = (plain_calls.map { "module.#{_1}" } + observed.keys + changed_addresses).uniq
      addresses.filter_map { instance(_1) }.sort_by(&:name)
    end

    # As Terraform sums it up: "Plan: 1 to import, 2 to add, 1 to change, 0 to destroy." without "Plan:", or "No changes."
    def summary
      counts = Hash.new(0)
      changes.each do |change|
        actions = change.dig("change", "actions")
        counts[:import] += 1 if change.dig("change", "importing")
        counts[:add] += 1 if actions.include?("create")
        counts[:change] += 1 if actions == [ "update" ]
        counts[:destroy] += 1 if actions.include?("delete")
        counts[:forget] += 1 if actions.include?("forget")
      end
      if counts.values.sum.zero?
        return output_changes? ? "Changes to outputs only." : "No changes."
      end

      parts = []
      parts << "#{counts[:import]} to import" if counts[:import].positive?
      parts += [ "#{counts[:add]} to add", "#{counts[:change]} to change", "#{counts[:destroy]} to destroy" ]
      parts << "#{counts[:forget]} to forget" if counts[:forget].positive?
      "#{parts.join(', ')}."
    end

    private

    def instance(address)
      base, key, index = address.match(ADDRESS)&.captures
      return nil unless base && vm_module?(base, address)

      # Size as vSphere reports it; for an instance not created yet, as its instance file declares, so capacity counts
      # it (P2-SIZES).
      vm = observed.dig(address, "vsphere_virtual_machine") || planned_vm(address) || {}
      record = observed.dig(address, "cloudflare_record") || {}
      action = action(address)
      in_git, in_state = in_git?(base, key || index, action), observed.key?(address)
      # An instance not created yet, or no longer in git, is drifted as a whole: no per-resource rows.
      drift = in_git && in_state ? Runs::Drift.new(@plan).for(address) : []
      Instance.new(name: key || index || base, address:, in_git:, in_state:,
                   planned_action: action, power_state: vm["power_state"], num_cpus: vm["num_cpus"], memory_mb: vm["memory"],
                   disk_gb: Array(vm["disk"]).first&.fetch("size", nil), ipv4: vm["default_ip_address"].presence,
                   dns_name: record["hostname"].presence, guest_id: vm["guest_id"], drift:, fleet_agent: in_git ? fleet_agent(base) : nil)
    end

    # As the call declares it (P1-AGENTS): its literal, or the module's default when it leaves it out (review R81-3), and
    # nil when an expression decides it, which the plan can't show.
    def fleet_agent(base)
      call = vm_calls.fetch(base)
      expression = call.dig("expressions", "fleet_agent")
      value = expression ? expression["constant_value"] : call.dig("module", "variables", "fleet_agent", "default")
      [ true, false ].include?(value) ? value : nil
    end

    # A vm module instance: its call uses modules/vm, or state shows a VM in it.
    def vm_module?(base, address) = vm_calls.key?(base) || observed.key?(address)

    # Declared in git: a plain call that exists, or an indexed call's key that the plan doesn't delete.
    def in_git?(base, key, action)
      call = vm_calls[base] or return false
      return true unless indexed?(call)

      key && action != "delete"
    end

    def vm_calls
      @vm_calls ||= (@plan.dig("configuration", "root_module", "module_calls") || {}).select { |_, call| call["source"].to_s.match?(VM_MODULE) }
    end

    def plain_calls = vm_calls.reject { |_, call| indexed?(call) }.keys

    def indexed?(call) = call.key?("for_each_expression") || call.key?("count_expression")

    # A VM's planned values, for one the plan would create. Its address and power state are unknown until it exists.
    def planned_vm(address)
      child = Array(@plan.dig("planned_values", "root_module", "child_modules")).find { _1["address"].to_s == address } or return nil
      vm = Array(child["resources"]).find { _1["mode"] == "managed" && _1["type"] == "vsphere_virtual_machine" } or return nil
      vm["values"].to_h.slice("num_cpus", "memory", "disk", "guest_id")
    end

    # module instance address => { resource type => values }, from the refreshed state the plan started from.
    def observed
      @observed ||= Array(@plan.dig("prior_state", "values", "root_module", "child_modules")).each_with_object({}) do |child, found|
        resources = Array(child["resources"]).select { _1["mode"] == "managed" }
        vm = resources.find { _1["type"] == "vsphere_virtual_machine" } or next
        found[child["address"].to_s] = { "vsphere_virtual_machine" => vm["values"], "cloudflare_record" => resources.find { _1["type"] == "cloudflare_record" }&.dig("values") }
      end
    end

    def changed_addresses = changes.filter_map { _1["module_address"] }.select { vm_calls.key?(_1[ADDRESS, 1]) }.uniq

    def changes = Array(@plan["resource_changes"]).reject { [ [ "no-op" ], [ "read" ] ].include?(_1.dig("change", "actions")) && !_1.dig("change", "importing") }

    def output_changes? = (@plan["output_changes"] || {}).values.any? { _1["actions"] != [ "no-op" ] }

    # The strongest action on any of the module instance's resources.
    def action(address)
      actions = changes.select { _1["module_address"] == address }.map { _1.dig("change", "actions") }
      return "no-op" if actions.empty?
      return "replace" if actions.any? { _1.include?("create") && _1.include?("delete") }
      return "delete" if actions.any? { _1 == [ "delete" ] }
      return "create" if actions.any? { _1 == [ "create" ] }

      "update"
    end
  end
end
