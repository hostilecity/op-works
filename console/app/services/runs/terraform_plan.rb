module Runs
  # What a tenant root's plan says about its instances (P1-IMPORT), read from `terraform show -json`: each vm module
  # instance in git, what refreshed state holds for it (observed in vSphere), and what the plan would do to it.
  #
  # A vm module called with for_each or count (platform's spike VMs) is one instance per key, named by its key, from
  # state and the plan's changes; the call itself is not an instance (review R76-3).
  #
  # Every instance file calls the one modules/vm (VM-ONE-SHAPE, ADR 0023 point 9). disk_label and disk_count: what state
  # holds for its disks, which the one-shape conversion reads (Generated::OneShapeConversion).
  class TerraformPlan
    # network and declared: what the instance's module call in git says (review of ACCESS-SEGMENTS part 3), nil for a
    # call with for_each or count or one not in git. network: the port group its network_id names. declared: its values
    # as Generated::InstanceFile takes them, when every one is a literal, for checking the file against that form.
    Instance = Data.define(:name, :address, :in_git, :in_state, :planned_action, :power_state, :num_cpus, :memory_mb,
                           :disk_gb, :ipv4, :dns_name, :guest_id, :drift, :ovf_path, :network, :declared, :disk_label,
                           :disk_count)
    # modules/placement's outputs a network_id names: tenant_network_id, or network_ids.<legacy network>.
    NETWORK_REFERENCE = /\Amodule\.placement\.(?:(tenant)_network_id|network_ids\.(public|protected|private))\z/

    # modules/vm, the one VM module, for created, imported and moved VMs alike (VM-ONE-SHAPE).
    VM_MODULE = %r{(?:\A|/)modules/vm\z}
    ADDRESS = /\Amodule\.([^.\[]+)(?:\["([^"\]]+)"\]|\[(\d+)\])?\z/

    def initialize(json) = @plan = json

    def self.parse(text) = new(JSON.parse(text))

    def instances
      addresses = (plain_calls.map { "module.#{_1}" } + observed.keys + changed_addresses).uniq
      addresses.filter_map { instance(_1) }.sort_by(&:name)
    end

    # A root variable's value as the plan took it (ACCESS-V3: the network project's tenant settings, NetworkSetting), or nil.
    def variable(name) = @plan.dig("variables", name, "value")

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

    # Each Cloudflare Tunnel's route records in the plan (CLOUDFLARE-TUNNEL-SERVICE): { instance => { hostname => state } },
    # from the tunnel files' modules (module.tunnel_<instance>). in_place: in state, and neither changed outside Terraform
    # nor to be changed; drifted: changed in Cloudflare since the last apply, which the next apply puts back; pending:
    # its change isn't applied yet, a record not in state or one main deletes.
    TUNNEL_RECORD = /\Amodule\.tunnel_(?<vm>[a-z][a-z0-9-]{0,61}[a-z0-9])\.cloudflare_record\.route\["(?<host>[^"]{1,253})"\]\z/

    def tunnel_records
      found = Hash.new { |hash, key| hash[key] = {} }
      Array(@plan.dig("prior_state", "values", "root_module", "child_modules")).flat_map { Array(_1["resources"]) }.each do |resource|
        (match = TUNNEL_RECORD.match(resource["address"].to_s)) && found[match[:vm]][match[:host]] = "in_place"
      end
      Array(@plan["resource_drift"]).each { |change| (match = TUNNEL_RECORD.match(change["address"].to_s)) && found[match[:vm]][match[:host]] = "drifted" }
      changes.each do |change|
        match = TUNNEL_RECORD.match(change["address"].to_s) or next
        found[match[:vm]][match[:host]] = found[match[:vm]].key?(match[:host]) && change.dig("change", "actions") != %w[delete] ? "drifted" : "pending"
      end
      Array(@plan.dig("configuration", "root_module", "module_calls")&.keys).grep(/\Atunnel_/).each { found[_1.delete_prefix("tunnel_")] }
      found.to_h
    end

    # What the plan would do, as one SHA-256: each managed resource's address, actions and planned values (FR-S.2). An
    # approval binds to it; the merged commit's plan must have the same. Refreshed "before" values are left out, since
    # they move between two plans minutes apart without the change being any different.
    def fingerprint
      changes = Array(@plan["resource_changes"]).filter_map do |change|
        actions = change.dig("change", "actions")
        next if change["mode"] == "data" || [ %w[no-op], %w[read] ].include?(actions)

        # deposed and index tell apart objects sharing an address (review R88-6).
        [ change["address"], change["deposed"], change["index"], actions, *change.fetch("change").values_at("after", "after_unknown", "after_sensitive") ].to_json
      end
      outputs = (@plan["output_changes"] || {}).reject { |_, change| change["actions"] == %w[no-op] }.sort.map { |name, change| [ name, change["actions"], change["after"] ] }
      # Keyed: planned values hold sensitive ones in clear, and the fingerprint is stored and shown (review R88-7).
      OpenSSL::HMAC.hexdigest("SHA256", self.class.fingerprint_key, [ changes.sort, outputs ].to_json)
    end

    # The same on web and worker, both of which have SECRET_KEY_BASE; never a credential's key.
    def self.fingerprint_key = Rails.application.key_generator.generate_key("op-works plan fingerprint", 32)

    # Whether the plan changes a VM's vCPU or memory, which vSphere does only with the VM powered off (FR-2.3): the
    # provider shuts it down and starts it again, so approval needs a confirmation.
    def power_off?
      Array(@plan["resource_changes"]).any? do |change|
        next false unless change["type"] == "vsphere_virtual_machine" && change.dig("change", "actions") == %w[update]

        before, after = change.fetch("change").values_at("before", "after").map(&:to_h)
        %w[num_cpus memory].any? { before[_1] != after[_1] }
      end
    end

    # The disk check (VM-ONE-SHAPE, spike #239): every in-place update of a VM may change its disks only by a larger size
    # on a disk with the same label. The provider matches disks by label, so a wrong label in a file plans the disk's
    # deletion and a new empty one (an imported or moved VM) or a relabel (a created one), and the provider stops
    # neither: this is the only guard. A replace of any VM, which deletes its disks with it, is refused too, whatever the
    # change; a delete alone is a retire's, checked against its kind (ChangeRequestWork). One refusal per VM, as words, or
    # none.
    def disk_refusals
      changes.filter_map do |change|
        next unless change["mode"] == "managed" && change["type"] == "vsphere_virtual_machine"

        actions = change.dig("change", "actions")
        next "The plan would replace #{vm_name(change)}, deleting its disks: refused." if actions.include?("create") && actions.include?("delete")
        next unless actions == %w[update]

        before, after = change.fetch("change").values_at("before", "after").map { Array(_1.to_h["disk"]) }
        unknown = Array(change.dig("change", "after_unknown", "disk"))
        next if before == after

        why = disk_difference(before, after, unknown) or next
        labels = before.map { _1["label"] }.compact.uniq
        "The plan would change #{vm_name(change)}'s disks beyond growing #{labels.any? ? labels.to_sentence : 'its disk'} (#{why}): refused."
      end
    end

    # Module addresses of instances the plan would destroy, alone or by replacing them.
    def destroying = instances.select { %w[delete replace].include?(_1.planned_action) }.map(&:address)

    # Each managed resource the plan changes or imports, as resource_changes has it (TENANT-MOVE's move check).
    def managed_changes = changes.select { _1["mode"] == "managed" }

    # Each managed resource the plan changes, by address: its actions.
    def resource_actions = changes.select { _1["mode"] == "managed" }.to_h { [ _1["address"], _1.dig("change", "actions") ] }

    # The managed resources the root's state held when it was planned (prior_state), by address: none for a root that
    # holds nothing, such as a new tenant's empty root (TENANT-CREATE), whose data sources aren't counted.
    def state_resources
      walk = ->(mod) { Array(mod["resources"]).select { _1["mode"] == "managed" }.map { _1["address"] } + Array(mod["child_modules"]).flat_map(&walk) }
      walk.(@plan.dig("prior_state", "values", "root_module") || {})
    end

    # The managed resources the plan changes in one module instance (module.<name>), as resource_changes has them.
    def module_changes(address) = changes.select { _1["mode"] == "managed" && _1["module_address"] == address }

    # Addresses of managed resources matching pattern that the plan would delete, alone or by replacing them.
    def removing(pattern)
      changes.filter_map { _1["address"] if _1["mode"] == "managed" && _1.dig("change", "actions").include?("delete") && pattern.match?(_1["address"].to_s) }
    end

    private

    # Why two disk lists differ beyond a grow, or nil when every disk keeps its label and its other settings and none
    # shrinks. A setting only known after the apply (computed) is the provider's, not the change's.
    # The VM's name as its module instance has it: the key of a for_each or count call, else the call's name.
    def vm_name(change)
      base, key, index = change["module_address"].to_s.match(ADDRESS)&.captures
      key || index || base || change["address"]
    end

    def disk_difference(before, after, unknown)
      return "#{before.size} #{'disk'.pluralize(before.size)} before, #{after.size} after" unless before.size == after.size

      before.zip(after).each_with_index do |(old, new), i|
        old, new = old.to_h, new.to_h
        return "#{old['label'].inspect} relabelled #{new['label'].inspect}" if old["label"] != new["label"]
        return "#{old['label'].inspect}'s new size isn't known before the apply" unless new["size"].is_a?(Integer)
        return "#{old['label'].inspect} shrunk from #{old['size']} to #{new['size']} GB" if new["size"] < old["size"].to_i

        computed = unknown[i].is_a?(Hash) ? unknown[i].select { _2 == true }.keys : []
        others = ((old.keys | new.keys) - [ "size", *computed ]).select { old[_1] != new[_1] }.sort
        return "#{old['label'].inspect}'s #{others.first(3).to_sentence} would change" if others.any?
      end
      nil
    end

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
      # Its Cloudflare Access resources' drift too (CLOUDFLARE-ACCESS-SERVICE, ADR 0025 point 6): its access-control file's
      # module, shown on its Configuration card like any other.
      drift = in_git && in_state ? Runs::Drift.new(@plan).then { _1.for(address) + _1.for("module.access_control_#{key || index || base}") } : []
      disks = Array(vm["disk"])
      Instance.new(name: key || index || base, address:, in_git:, in_state:,
                   planned_action: action, power_state: vm["power_state"], num_cpus: vm["num_cpus"], memory_mb: vm["memory"],
                   disk_gb: Array(vm["disk"]).first&.fetch("size", nil), ipv4: GuestAddress.pick(vm["default_ip_address"], vm["guest_ip_addresses"]),
                   dns_name: record["hostname"].presence, guest_id: vm["guest_id"], drift:,
                   # The OVA it was (or will be) created from, as state or the plan records it (P3-PROMOTE): one retirement keeps.
                   ovf_path: Array(vm["ovf_deploy"]).first&.dig("local_ovf_path").presence,
                   network: (network(base) if plain?(base, key || index)), declared: (declared(base) if plain?(base, key || index)),
                   disk_label: disks.first&.fetch("label", nil).presence, disk_count: (disks.size if vm.key?("disk")))
    end

    def plain?(base, key) = key.nil? && vm_calls.key?(base) && !indexed?(vm_calls.fetch(base))

    # The port group the call's network_id names, from the references Terraform lists for it.
    def network(base)
      Array(vm_calls.fetch(base).dig("expressions", "network_id", "references")).filter_map { NETWORK_REFERENCE.match(_1)&.captures&.compact&.first }.first
    end

    # The call's arguments as InstanceFile's values, or nil when one it needs isn't a literal: a file from before
    # VM-DNS-ZONE, whose zone was a variable, has none. image_ovf, dns_name and disk_label (a file from before VM-ONE-SHAPE
    # has none) are left out when the call doesn't set them.
    def declared(base)
      expressions = vm_calls.fetch(base)["expressions"].to_h
      literal = ->(key) { expressions.dig(key, "constant_value") }
      values = { "name" => literal.("name"), "network" => network(base), "num_cpus" => literal.("num_cpus"), "memory_mb" => literal.("memory"),
                 "disk_gb" => literal.("disk_gb"), "guest_id" => literal.("guest_id"), "dns_zone" => literal.("dns_zone") }
      return nil if values.values.any?(&:nil?)

      # fleet_agent: a file written before FLEET-AGENT-SERVICE has it, and is rendered with it again.
      agent = literal.("fleet_agent")
      values.merge("dns_name" => literal.("dns_name"), "image_ovf" => literal.("ovf_path"), "disk_label" => literal.("disk_label"),
                   "fleet_agent" => ([ true, false ].include?(agent) ? agent : nil)).compact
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
      vm["values"].to_h.slice("num_cpus", "memory", "disk", "guest_id", "ovf_deploy")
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
      # Forgetting a resource (a removed block) changes nothing in vSphere, nor does an import that plans no update
      # (review R103-6).
      actions = changes.select { _1["module_address"] == address }.map { _1.dig("change", "actions") } - [ [ "forget" ], [ "no-op" ] ]
      return "no-op" if actions.empty?
      return "replace" if actions.any? { _1.include?("create") && _1.include?("delete") }
      return "delete" if actions.any? { _1 == [ "delete" ] }
      return "create" if actions.any? { _1 == [ "create" ] }

      "update"
    end
  end
end
