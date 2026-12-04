module Runs
  # What a project's plan says about its instances (P1-IMPORT), read from `terraform show -json`: each vm module call in
  # git, what refreshed state holds for it (observed in vSphere), and what the plan would do to it.
  class TerraformPlan
    Instance = Data.define(:name, :address, :in_git, :in_state, :planned_action, :power_state, :num_cpus, :memory_mb,
                           :disk_gb, :ipv4, :dns_name, :guest_id)

    VM_MODULE = %r{(?:\A|/)modules/vm\z}

    def initialize(json) = @plan = json

    def self.parse(text) = new(JSON.parse(text))

    def instances
      names = (vm_calls + observed.keys).uniq.sort
      names.map do |name|
        vm = observed.dig(name, "vsphere_virtual_machine") || {}
        record = observed.dig(name, "cloudflare_record") || {}
        Instance.new(name:, address: "module.#{name}", in_git: vm_calls.include?(name), in_state: observed.key?(name),
                     planned_action: action(name), power_state: vm["power_state"], num_cpus: vm["num_cpus"], memory_mb: vm["memory"],
                     disk_gb: Array(vm["disk"]).first&.fetch("size", nil), ipv4: vm["default_ip_address"].presence,
                     dns_name: record["hostname"].presence, guest_id: vm["guest_id"])
      end
    end

    # "2 to add, 1 to change, 0 to destroy", or "No changes.", as Terraform says it.
    def summary
      counts = Hash.new(0)
      changes.each do |change|
        actions = change.dig("change", "actions")
        counts[:add] += 1 if actions.include?("create")
        counts[:change] += 1 if actions == [ "update" ]
        counts[:destroy] += 1 if actions.include?("delete")
      end
      return "No changes." if counts.values.sum.zero?

      "#{counts[:add]} to add, #{counts[:change]} to change, #{counts[:destroy]} to destroy."
    end

    private

    def vm_calls
      @vm_calls ||= (@plan.dig("configuration", "root_module", "module_calls") || {})
                    .select { |_, call| call["source"].to_s.match?(VM_MODULE) }.keys
    end

    # module name => { resource type => values }, from the refreshed state the plan started from.
    def observed
      @observed ||= Array(@plan.dig("prior_state", "values", "root_module", "child_modules")).each_with_object({}) do |child, found|
        name = child["address"].to_s[/\Amodule\.([^.\[]+)\z/, 1] or next
        resources = Array(child["resources"]).select { _1["mode"] == "managed" }
        vm = resources.find { _1["type"] == "vsphere_virtual_machine" } or next
        found[name] = { "vsphere_virtual_machine" => vm["values"], "cloudflare_record" => resources.find { _1["type"] == "cloudflare_record" }&.dig("values") }
      end
    end

    def changes = Array(@plan["resource_changes"]).reject { _1.dig("change", "actions") == [ "no-op" ] || _1.dig("change", "actions") == [ "read" ] }

    # The strongest action on any of the module's resources.
    def action(name)
      actions = changes.select { _1["module_address"] == "module.#{name}" }.map { _1.dig("change", "actions") }
      return "no-op" if actions.empty?
      return "replace" if actions.any? { _1.include?("create") && _1.include?("delete") }
      return "delete" if actions.any? { _1 == [ "delete" ] }
      return "create" if actions.any? { _1 == [ "create" ] }

      "update"
    end
  end
end
