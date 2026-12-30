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
    # rail: of its tenant's rails, the one its network_id names (ADR 0026), by posture.
    # mac_address: its network card's, as state holds it (VOLUME-REBUILD): never given out again (MacAddress).
    Instance = Data.define(:name, :address, :in_git, :in_state, :planned_action, :power_state, :num_cpus, :memory_mb,
                           :disk_gb, :ipv4, :dns_name, :guest_id, :drift, :ovf_path, :network, :declared, :disk_label,
                           :disk_count, :mac_address, :rail) do
      def initialize(mac_address: nil, rail: nil, **rest) = super
    end
    # modules/placement's outputs a network_id names: tenant_network_id, network_ids.<legacy network>, or rail_network_ids.<posture>.
    NETWORK_REFERENCE = /\Amodule\.placement\.(?:(tenant)_network_id|network_ids\.(public|protected|private))\z/
    RAIL_REFERENCE = /\Amodule\.placement\.rail_network_ids\.(public|protected|private)\z/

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
    # its change isn't applied yet: a record not made yet, being taken over or being deleted; differs: made, but not as main
    # says. Its change isn't applied yet, or one that stopped partway took a change made in Cloudflare into state, which
    # no plan tells apart. One taken over from another tunnel is the root's own resource (Generated::TunnelFile), whose content in the configuration names its tunnel's module.
    TUNNEL_RECORD = /\Amodule\.tunnel_(?<vm>[a-z][a-z0-9-]{0,61}[a-z0-9])\.cloudflare_record\.route\["(?<host>[^"]{1,253})"\]\z/

    # The hostname of a route's record, by its address, or nil for any other.
    def self.record_hostname(address) = TUNNEL_RECORD.match(address.to_s)&.[](:host) || Generated::TunnelFile.hostname_at(address)

    def tunnel_records
      found = Hash.new { |hash, key| hash[key] = {} }
      Array(@plan.dig("prior_state", "values", "root_module", "child_modules")).flat_map { Array(_1["resources"]) }.each do |resource|
        (match = tunnel_record(resource["address"])) && found[match[:vm]][match[:host]] = "in_place"
      end
      Array(@plan.dig("prior_state", "values", "root_module", "resources")).each { |resource| (match = tunnel_record(resource["address"])) && found[match[:vm]][match[:host]] = "in_place" }
      Array(@plan["resource_drift"]).select { Drift.outside?(_1) }.each { |change| (match = tunnel_record(change["address"])) && found[match[:vm]][match[:host]] = "drifted" }
      changes.each do |change|
        match = tunnel_record(change["address"]) or next
        next if found[match[:vm]][match[:host]] == "drifted" && change.dig("change", "actions") != %w[delete] # what puts it back
        made = found[match[:vm]].key?(match[:host]) && change.dig("change", "actions") != %w[delete] && !change.dig("change", "importing")
        found[match[:vm]][match[:host]] = made ? "differs" : "pending"
      end
      Array(@plan.dig("configuration", "root_module", "module_calls")&.keys).grep(/\Atunnel_/).each { found[_1.delete_prefix("tunnel_")] }
      found.to_h
    end

    # The tunnel's instance and the hostname of a route's record, or nil for any other address.
    def tunnel_record(address)
      match = TUNNEL_RECORD.match(address.to_s) and return match
      host = Generated::TunnelFile.hostname_at(address) or return
      declared = Array(@plan.dig("configuration", "root_module", "resources")).find { _1["address"] == address }
      vm = Array(declared&.dig("expressions", "content", "references")).filter_map { _1[/\Amodule\.tunnel_([a-z0-9-]+)\.tunnel_id\z/, 1] }.first
      { vm:, host: } if vm
    end
    private :tunnel_record

    # What the plan would do, as one SHA-256: each managed resource's address, actions and planned values (FR-S.2). An
    # approval binds to it; the merged commit's plan must have the same. Refreshed "before" values are left out, but
    # those an update changes (changed_from): approving a disk's 20 to 40 GB isn't approving 30 to 40, nor a CPU changed by
    # hand since and put back, which takes the VM down. The rest are left out, since
    # they move between two plans minutes apart without the change being any different. So are the planned values that only
    # carry on what was read (reported).
    # whole: as it was before that (2026-12-23), with those too, for a change approved or planned then (approved_as?).
    def fingerprint(whole: false)
      changes = Array(@plan["resource_changes"]).filter_map do |change|
        actions = change.dig("change", "actions")
        next if change["mode"] == "data" || [ %w[no-op], %w[read] ].include?(actions)

        # deposed and index tell apart objects sharing an address (review R88-6).
        planned = change.fetch("change").values_at("after", "after_unknown", "after_sensitive")
        left_out = whole ? [] : reported(change)
        planned = planned.map { _1.is_a?(Hash) ? _1.except(*left_out) : _1 } if left_out.any?
        from = [ changed_from(change) ] if !whole && actions == %w[update]
        [ change["address"], change["deposed"], change["index"], actions, *planned, *from ].to_json
      end
      outputs = (@plan["output_changes"] || {}).reject { |_, change| change["actions"] == %w[no-op] }.sort.map { |name, change| [ name, change["actions"], change["after"] ] }
      # Keyed: planned values hold sensitive ones in clear, and the fingerprint is stored and shown (review R88-7).
      OpenSSL::HMAC.hexdigest("SHA256", self.class.fingerprint_key, [ changes.sort, outputs ].to_json)
    end

    # Everything an apply of the plan acts on, for an approval to stand once main has moved (Runs::MainMoved): the
    # fingerprint, and what it leaves out. That is each resource Terraform imports, or whose record moves, though nothing
    # is done to the thing itself; what it is that is deleted, made again or forgotten; the data it reads as it applies; which
    # provider, and which Terraform; what is unknown of an output; and every variable it was given, but the tenants file's,
    # which is compared in git. What only reports on a thing is left out, as it moves by itself. nil, which never matches, for
    # a plan that isn't whole or has a part that nothing here reads.
    def exact_fingerprint
      return if unfinished || unread_changes.any?

      acted = Array(@plan["resource_changes"]).filter_map do |change|
        actions, importing = change.fetch("change").values_at("actions", "importing")
        next if actions == %w[no-op] && !importing && change["previous_address"].blank?

        gone = change.dig("change", "before") if actions.intersect?(%w[delete forget])
        gone = gone.reject { |key, _| PlanSettings.reported?(change["type"], key) } if gone.is_a?(Hash)
        read = change["change"].values_at("after", "after_unknown") if change["mode"] == "data"
        [ *change.values_at("address", "previous_address", "mode", "type", "provider_name", "deposed", "index"), actions, importing, gone, read ].to_json
      end
      outputs = output_changes.sort.map { |name, change| [ name, *change.values_at("actions", "after_unknown", "after_sensitive") ] }
      given = (@plan["variables"] || {}).except("tenants").sort
      OpenSSL::HMAC.hexdigest("SHA256", self.class.fingerprint_key, [ "exact", fingerprint, acted.sort, outputs, given, @plan["terraform_version"] ].to_json)
    end

    # Whether this is the plan an approval bound to. One from before the reported values were left out bound to them as
    # well, so it holds only while they are the same too: never for less than was approved.
    def approved_as?(hash) = [ fingerprint, fingerprint(whole: true) ].include?(hash)

    # The same on web and worker, both of which have SECRET_KEY_BASE; never a credential's key.
    def self.fingerprint_key = Rails.application.key_generator.generate_key("op-works plan fingerprint", 32)

    # Whether the plan powers a VM off, so approval needs a confirmation: a change of its vCPU, memory, disk.EnableUUID or
    # another setting of PlanSettings::RESTARTS,
    # which vSphere makes only with the VM off, so the provider shuts it down and starts it again (FR-2.3; ADR 0017's
    # amendment: the first volume change on an existing instance turns disk.EnableUUID on); or a grow of a volume attached
    # to a VM, which ESXi refuses while the VM runs (VOLUMES-SPIKE, #142), so the worker powers it off for the grow and
    # back on (owner, 2026-12-20).
    def power_off? = power_changes.any? || growing_attached_volumes.any?

    # The names of the VMs power_off? is true for, so a change's summary names each, one changed on main's behalf too
    # (CHANGE-PAGE).
    # Whether it creates the instance called name, or makes it again.
    def makes?(name) = resource_changes.any? { _1["address"] == "module.#{name}.vsphere_virtual_machine.this" && Array(_1.dig("change", "actions")).include?("create") }

    def powering_off = (power_changes.map { vm_name(_1) } + growing_attached_volumes.map(&:instance)).compact.uniq

    # Of those, the VMs whose power goes off only for a grow and which are off already: the worker leaves them off.
    def off_already = growing_attached_volumes.select { attached_volumes.dig(_1.path, :power_state) == "off" }.map(&:instance).uniq

    # The VMs the plan changes in place, or makes again, that are off. The provider turns each on once it has, whatever it was
    # before; the worker stops it again (Runs::ApplyJob#left_off).
    def found_off
      managed_changes.select { _1["type"] == "vsphere_virtual_machine" && (Array(_1.dig("change", "actions")) & %w[update create]).any? && _1.dig("change", "before", "power_state") == "off" }.map { vm_name(_1) }.compact.uniq
    end

    # The volumes the plan grows while they are attached to a VM: the worker powers each VM off for the apply.
    def growing_attached_volumes = volumes.select { _1.instance && _1.actions == %w[update] && _1.planned_gb.to_i > _1.recorded_gb.to_i }

    # A volume (ADR 0017) as the plan sees it: its vsphere_virtual_disk's address and file; the size Terraform's state
    # records (recorded_gb), which the provider never reads back from vSphere, so a grow that failed on ESXi's lock still
    # records the new size (VOLUMES-SPIKE, #142, quirk 1); the size vSphere reports (real_gb), from the refreshed VM it is
    # attached to, nil when it is attached to none or its VM doesn't say (attached_volumes); the size the plan sets (planned_gb), nil when the plan deletes it; the
    # plan's actions on it; and the instance it is attached to, at which SCSI unit (its target, as the console numbers it). declared_gb: its size as git declares
    # it, nil when git no longer does; declared_by: the instance whose module call attaches it in git, nil for a volume
    # declared alone (unattached, in a retired instance's volumes file, VOLUME-DISKS part 2).
    Volume = Data.define(:address, :path, :recorded_gb, :real_gb, :planned_gb, :actions, :instance, :unit_number, :declared_gb, :declared_by, :create_directories) do
      def initialize(create_directories: nil, **rest) = super

      # Whether state's size isn't the one vSphere has: never trusted for a grow (stale_volume_refusals).
      def stale? = !real_gb.nil? && !recorded_gb.nil? && real_gb != recorded_gb
    end

    def volumes
      recorded = root_disks(@plan.dig("prior_state", "values", "root_module"))
      planned = root_disks(@plan.dig("planned_values", "root_module"))
      actions = changes.select { _1["type"] == "vsphere_virtual_disk" }.to_h { [ _1["address"], _1.dig("change", "actions") ] }
      (recorded.keys | planned.keys).sort.map do |address|
        path = self.class.volume_path((planned[address] || recorded[address])["vmdk_path"])
        on = attached_volumes[path] || {}
        Volume.new(address:, path:, recorded_gb: recorded.dig(address, "size"), real_gb: on[:size], planned_gb: planned.dig(address, "size"),
                   actions: actions[address] || %w[no-op], instance: on[:instance], unit_number: on[:unit],
                   declared_gb: declared_disk(address, "size"), declared_by: attaching_calls[address], create_directories: declared_disk(address, "create_directories"))
      end
    end

    # The volumes' files the plan creates, by path: whether Terraform makes each one's folder (Runs::VolumeFolders). Only a
    # path as the console writes it (InstanceFile::VOLUME_PATH), on the volumes' own datastore: a disk written by hand may
    # be anywhere, and its folder is Terraform's to see to.
    def new_volume_files
      changes.select { _1["mode"] == "managed" && _1["type"] == "vsphere_virtual_disk" && _1.dig("change", "actions") == %w[create] }.map { _1.dig("change", "after").to_h }
             .select { Generated::InstanceFile::VOLUME_PATH.match?(_1["vmdk_path"].to_s) && _1["datastore"] == VsphereGuestinfo::DATASTORE }
             .to_h { [ _1["vmdk_path"], _1["create_directories"] == true ] }
    end

    # A volume's SCSI target, as the console and the guest number it, from the provider's unit_number, which skips the
    # controller's own target 7 (assignDisk: unit_numbers 7 to 14 are targets 8 to 15; modules/vm maps it back).
    def self.scsi_target(unit_number) = unit_number.is_a?(Integer) && unit_number >= 7 ? unit_number + 1 : unit_number

    # A disk file's path as the vm module and vsphere_virtual_disk give it, without a "[datastore] " prefix, a leading
    # slash or a doubled one, whichever the provider reports.
    def self.volume_path(path) = path.to_s.sub(/\A\[[^\]]*\]\s*/, "").squeeze("/").delete_prefix("/")

    # A create of a rebuild marker (VOLUME-REBUILD), whatever it holds: the first plan after modules/vm took the marker
    # creates it for every VM, a move's target creates it beside the VM and record it imports, and a revert's source with
    # its value. A create never triggers a replace (replace_triggered_by fires on an update or a replace only) and changes
    # nothing in vSphere, so no plan check counts it (managed_changes, resource_actions; review of #359), and it is
    # neither an action on the instance nor drift (Runs::Drift).
    def self.marker_create?(change)
      change["type"] == "terraform_data" && change["name"] == "rebuild" && change.dig("change", "actions") == %w[create]
    end

    # Whether the plan creates the rebuild marker of the module instance at address (module.<name>): its state has none.
    def marker_created?(address) = changes.any? { _1["module_address"] == address && self.class.marker_create?(_1) }

    # What the rebuild marker of the module instance at address holds in the state the plan started from, or nil.
    def marker_in_state(address)
      child = Array(@plan.dig("prior_state", "values", "root_module", "child_modules")).find { _1["address"].to_s == address } or return nil
      Array(child["resources"]).find { _1["mode"] == "managed" && _1["type"] == "terraform_data" && _1["name"] == "rebuild" }&.dig("values", "input")
    end

    # The id of the VM state holds in the module instance at address (vSphere's UUID, as the provider has it), or nil.
    def state_vm_id(address) = observed.dig(address, "vsphere_virtual_machine", "id")

    # The plan's change of the VM in the module instance at address (module.<name>), or nil when it changes none.
    def vm_change(address) = changes.find { _1["mode"] == "managed" && _1["module_address"] == address && _1["type"] == "vsphere_virtual_machine" }

    # A VM's first network card's MAC address in values (state's or a plan's), or nil.
    def self.mac_address(values) = Array(values.to_h["network_interface"]).first.to_h["mac_address"].presence

    # What a rebuild records of the VM it replaces, before the apply (Runs::VolumeSequence#rebuild_apply): its id (the
    # provider's, vSphere's UUID), its MAC address and its disks, from the plan's VM change. A rebuild whose apply stopped
    # after the old VM was destroyed is finished from this (refuse_rebuild_plan!, rebuild_refusal).
    def self.rebuild_identity(change)
      before = change.dig("change", "before").to_h
      disks = Array(before["disk"]).map { _1.to_h.slice("label", "size", "path", "attach", "unit_number") }
      { "id" => before["id"], "mac_address" => mac_address(before), "disks" => disks }
    end

    # The disk check (VM-ONE-SHAPE, spike #239; volumes, VOLUME-DISKS): one refusal per VM or volume, as words, or none.
    #
    # Every in-place update of a VM may change its system disk only by a larger size on the same label. The provider
    # matches disks by label, so a wrong label in a file plans the disk's deletion and a new empty one (an imported or
    # moved VM) or a relabel (a created one), and the provider stops neither: this is the only guard. A replace of any
    # VM, which deletes its system disk with it, is refused too, whatever the change; a delete alone is a retire's, checked
    # against its kind (ChangeRequestWork).
    #
    # A volume attached to a VM (attach, matched by its file) may be added, but never relabelled, moved to another unit,
    # changed otherwise or detached; its vsphere_virtual_disk may be created or grown, but never shrunk, replaced or
    # deleted. deleting: the files of volumes the change is a Delete of, whose deletion alone is allowed, and only while no
    # VM has them (delete_refusal).
    #
    # growing: the files of volumes the change is a Grow of, whose instance the worker powers off for the apply
    # (Runs::VolumeSequence): their grow isn't refused for a running instance. Any other grow of an attached volume is.
    #
    # rebuilding: the instance the change is a rebuild of (ADR 0017, VOLUME-REBUILD), whose VM alone may be replaced, and
    # only when the new VM has the same system disk label, a disk no smaller, and every volume attached again at the same
    # unit from the same file, with none added or left off, and the static MAC address the rebuild's file sets
    # (rebuild_mac; owner, 2026-12-21). Its volumes' files are checked as any change's: never deleted or replaced.
    # rebuilt_from: what the rebuild recorded of the VM it replaces (rebuild_identity), for a plan that finishes it once
    # the old VM is gone: the VM's create alone is then checked against it, as its replace would be.
    #
    # Whatever the change, a VM given a static MAC address outside ESXi's static range (00:50:56:00:00:00 to
    # 00:50:56:3f:ff:ff), such as one of the 00:0c:29 ones ESXi generates, is refused: ESXi wouldn't power it on.
    def disk_refusals(deleting: [], growing: [], rebuilding: nil, rebuilt_from: nil, rebuild_mac: nil)
      deleting = deleting.map { self.class.volume_path(_1) }
      growing = growing.map { self.class.volume_path(_1) }
      vm_disk_refusals(rebuilding, rebuilt_from, rebuild_mac) + static_mac_refusals + volume_refusals(deleting, growing)
    end

    # Module addresses of instances the plan would destroy, alone or by replacing them.
    # The instance a volume's file is attached to, as the refreshed VMs show it (attached_volumes), or nil: what a Grow's
    # power sequence goes by (Runs::VolumeSequence), not the shape of the change's files.
    def attached_instance(path) = attached_volumes.dig(self.class.volume_path(path), :instance)

    # The SCSI unit a volume's file is at, as an instance's file numbers it, or nil.
    def volume_unit(path) = attached_volumes.dig(self.class.volume_path(path), :unit)

    # What a disk is given by its place in the list on a VM whose disks Terraform matches by position: after one is taken
    # out, those behind it take what the one before had.
    BY_POSITION = %w[uuid key device_address storage_policy_id].freeze

    # Why the plan isn't the Detach of the volume at path from the instance called name, and that alone, or nil
    # (VOLUME-DELETE-ATTACHED): one update of its VM, whose disks are those it has less this one, each as it is.
    def detach_refusal(name, path)
      return "The plan isn't whole" if unfinished || unread_changes.any?

      own = managed_changes.find { _1["address"] == "module.#{name}.vsphere_virtual_machine.this" }
      others = managed_changes.reject { _1.equal?(own) }.map { "#{Array(_1.dig('change', 'actions')).join(' and ')} #{_1['address']}" }
      return "The plan would also #{others.first(3).to_sentence}" if others.any?
      return "The plan wouldn't take #{path} off #{name}" unless own
      return "The plan would #{Array(own.dig('change', 'actions')).join(' and ')} #{name}" unless own.dig("change", "actions") == %w[update]

      settings = PlanAction.new(own, root: nil).changed.reject { _1.top == "disk" || PlanSettings.reported?(own["type"], _1.key) }.map(&:name)
      return "The plan would also change #{name}'s #{settings.first(3).to_sentence}" if settings.any?

      left_off_refusal(own["change"], name, self.class.volume_path(path))
    end

    def destroying = instances.select { %w[delete replace].include?(_1.planned_action) }.map(&:address)

    # Each managed resource the plan changes or imports, as resource_changes has it (TENANT-MOVE's move check).
    # A create of a rebuild marker is left out (marker_create?).
    def managed_changes = changes.select { _1["mode"] == "managed" && !self.class.marker_create?(_1) }

    # Everything the plan would do, for a change's summary to account for (Runs::ChangeSummary): every resource change, of
    # any mode, but a no-op and a data source's read.
    def resource_changes = changes

    # Each output the plan changes: { name => its change }.
    def output_changes = (@plan["output_changes"] || {}).reject { |_, change| change["actions"] == %w[no-op] }

    # Whether applying it would change nothing: no resource or output, no record that moves in the state, and no rebuild marker
    # (marker_create?). The state may still be written with what the plan read. And Terraform finished it, with no check that failed.
    def does_nothing? = changes.empty? && moves.empty? && output_changes.empty? && unread_changes.empty? && unfinished.nil? && failed_checks.empty?

    # The checks (check blocks, conditions) that failed, or that Terraform couldn't make.
    def failed_checks = Array(@plan["checks"]).reject { %w[pass unknown].include?(_1["status"]) }.map { _1.dig("address", "to_display").to_s }

    # The same plan without what it does to the resources of a module (Runs::SignInWork).
    def without(prefix)
      left = %w[resource_changes resource_drift].to_h { |section| [ section, Array(@plan[section]).reject { _1["address"].to_s.start_with?(prefix) } ] }
      self.class.new(@plan.merge(left))
    end

    # A plan of only a part (-target), which Terraform calls incomplete for that alone.
    def of_part = self.class.new(@plan.except("complete"))

    # Whether Terraform gave up partway.
    def stopped? = @plan["errored"] == true

    # What newer Terraform may plan beside resources and outputs, which nothing here reads: its address, by section.
    UNREAD = %w[deferred_changes action_invocations deferred_action_invocations].freeze

    def unread_changes = UNREAD.flat_map { |section| Array(@plan[section]).map { [ section, _1.is_a?(Hash) ? (_1["address"] || _1.dig("resource_change", "address")) : nil ] } }

    # Every resource of a type the state holds or the plan leaves, by address: its values, the planned ones over state's.
    # A part Terraform marks as sensitive reads "a hidden value". side: "before", state's alone. data: data sources, not
    # managed resources.
    def resources_of(type, data: false, side: "after")
      walk = ->(mod) { Array(mod.to_h["resources"]) + Array(mod.to_h["child_modules"]).flat_map(&walk) }
      held = walk.(@plan.dig("prior_state", "values", "root_module"))
      held += walk.(@plan.dig("planned_values", "root_module")) if side == "after"
      marks = Array(@plan["resource_changes"]).to_h { [ _1["address"], _1.dig("change", "#{side}_sensitive") ] }
      held.select { _1["type"] == type && (_1["mode"] == "data") == data }.to_h do |resource|
        values = PlanAction.masked(resource["values"], resource["sensitive_values"])
        [ resource["address"], PlanAction.masked(values, marks[resource["address"]]).then { _1.is_a?(Hash) ? _1 : {} } ]
      end
    end

    # Why the plan isn't the whole of what an apply would do, or nil: Terraform says it stopped, or left some for later.
    def unfinished
      return "Terraform stopped before it planned everything" if @plan["errored"] == true

      "Terraform left some of it for a later plan" if @plan["complete"] == false
    end

    # What changed outside Terraform since the last apply, for what this plan acts on: resource_drift's entries.
    def acted_on_drift
      acted = resource_changes.map { _1["address"] }
      Array(@plan["resource_drift"]).select { acted.include?(_1["address"]) }
    end

    # Addresses whose record moves, with nothing done to the thing itself.
    def only_moved = Array(@plan["resource_changes"]).select { _1["previous_address"].present? && _1.dig("change", "actions") == %w[no-op] && !_1.dig("change", "importing") }.map { _1["address"] }

    # Every resource whose record moves, whatever else is done to it: { its address now => the one it had }.
    def moves = Array(@plan["resource_changes"]).select { _1["previous_address"].present? }.to_h { [ _1["address"], _1["previous_address"] ] }

    # Each managed resource the plan changes, by address: its actions.
    def resource_actions = managed_changes.to_h { [ _1["address"], _1.dig("change", "actions") ] }

    # The managed resources the root's state held when it was planned (prior_state), by address: none for a root that
    # holds nothing, such as a new tenant's empty root (TENANT-CREATE), whose data sources aren't counted.
    def state_resources = managed_in_state.map { |_, resource| resource["address"] }

    # What differs in the root outside its instances and their Cloudflare Access (Drift#elsewhere).
    def drift_elsewhere = Drift.new(@plan).elsewhere(instances.flat_map { [ _1.address, "module.access_control_#{_1.name}" ] })

    # What an apply would do that wasn't changed outside Terraform: what main has that was never applied. Each thing by its
    # instance's name, or its address. What only the apply will know isn't one.
    # but: a change to leave out.
    def ahead(&but)
      outside = Array(@plan["resource_drift"]).index_by { _1["address"] }
      managed_changes.filter_map do |change|
        drift = outside[change["address"]]
        next if (drift && change.dig("change", "actions") != %w[update]) || but&.call(change)

        changed = PlanAction.new(change, root: nil).changed.reject { _1.unknown || PlanSettings.provider_only?(change["type"], _1) }.map(&:top)
        moved = drift ? PlanAction.new(drift, root: nil).changed.map(&:top) : []
        change["address"].to_s[ADDRESS_OF_VM, 1] || change["address"] if changed.empty? ? change.dig("change", "actions") != %w[update] : (changed - moved).any?
      end.uniq
    end

    ADDRESS_OF_VM = /\Amodule\.([^.\[]+)\.(?:vsphere_virtual_machine|cloudflare_record)\./

    # Whether an apply would do nothing at all to anything it manages.
    def no_changes? = resource_changes.empty? && unread_changes.empty? && unfinished.nil?

    # The instances an update of whose VM would wake: the provider starts one that isn't on once it has changed it, and only
    # one that was off is stopped again (found_off).
    def updated_while_suspended
      suspended = instances.select { _1.power_state && %w[on off].exclude?(_1.power_state) }.to_h { [ _1.address, _1.name ] }
      managed_changes.filter_map { suspended[_1["module_address"]] if _1["type"] == "vsphere_virtual_machine" && _1.dig("change", "actions") == %w[update] }
    end

    # The managed resources the plan changes in one module instance (module.<name>), as resource_changes has them.
    def module_changes(address) = changes.select { _1["mode"] == "managed" && _1["module_address"] == address }

    # Addresses of managed resources matching pattern that the plan would delete, alone or by replacing them.
    def removing(pattern)
      changes.filter_map { _1["address"] if _1["mode"] == "managed" && _1.dig("change", "actions").include?("delete") && pattern.match?(_1["address"].to_s) }
    end

    private

    # The settings of an update that only report on the thing as it is (PlanSettings.reported?), and that the plan leaves as
    # it read them: a VM's addresses, its configuration's version. One the plan sets, doesn't know yet or hides stays, and
    # so does every one of a type the tables don't have. VMware Tools' state stays when a network card changes, as without
    # Tools the provider restarts the VM to replace or remove one, and when the VM is powered off: without Tools its power
    # is cut rather than its guest shut down.
    def reported(change)
      before, after, *marks = change["change"].values_at("before", "after", "after_unknown", "after_sensitive", "before_sensitive")
      return [] unless change.dig("change", "actions") == %w[update] && before.is_a?(Hash) && after.is_a?(Hash) && marks.none?(true)

      after.keys.select do |key|
        next false unless PlanSettings.reported?(change["type"], key) && before.key?(key) && before[key] == after[key]
        next false if marks.any? { |mark| mark.is_a?(Hash) && marked?(mark[key]) }

        key != "vmware_tools_status" || (before["network_interface"] == after["network_interface"] && after["reboot_required"] != true && powering_off.exclude?(vm_name(change)))
      end
    end

    # Each setting an update changes, and what from: its path, a disk by its volume's file or its label, and its value
    # before. Not one that only reports on the thing, whose value may move by itself.
    def changed_from(change)
      PlanAction.new(change, root: nil).changed.reject { PlanSettings.reported?(change["type"], _1.key) }.map { [ _1.path, _1.before ] }.sort_by(&:to_json)
    end

    # Whether a mark (after_unknown, after_sensitive) says true anywhere. A list's has one for each of its items.
    def marked?(mark)
      case mark
      when Hash then mark.values.any? { marked?(_1) }
      when Array then mark.any? { marked?(_1) }
      else mark.present?
      end
    end

    # The VM updates vSphere makes only with the VM off (PlanSettings::RESTARTS), or that the plan itself says restart it.
    def power_changes
      @power_changes ||= Array(@plan["resource_changes"]).select do |change|
        next false unless change["type"] == "vsphere_virtual_machine" && change.dig("change", "actions") == %w[update]

        action = PlanAction.new(change, root: nil)
        change.dig("change", "after").to_h["reboot_required"] == true || action.changed.any? { PlanSettings.restarts?(action.type, _1) }
      end
    end

    def vm_disk_refusals(rebuilding, rebuilt_from, rebuild_mac)
      changes.filter_map do |change|
        next unless change["mode"] == "managed" && change["type"] == "vsphere_virtual_machine"

        actions = change.dig("change", "actions")
        next rebuild_refusal(change, rebuild_mac, rebuilt_from) if actions == %w[create] && rebuilt_from && rebuilding && vm_name(change) == rebuilding
        if actions.include?("create") && actions.include?("delete")
          next rebuild_refusal(change, rebuild_mac) if rebuilding && vm_name(change) == rebuilding

          next "The plan would replace #{vm_name(change)}, deleting its disks: refused."
        end
        next unless actions == %w[update]

        before, after = change.fetch("change").values_at("before", "after").map { Array(_1.to_h["disk"]).map(&:to_h) }
        unknown = Array(change.dig("change", "after_unknown", "disk"))
        next if before == after

        why = disk_difference(before, after.zip(unknown)) || (added_ahead(before, after) if matched_by_position?(change)) or next
        labels = before.reject { attached?(_1) }.map { _1["label"] }.compact.uniq
        "The plan would change #{vm_name(change)}'s disks beyond growing #{labels.any? ? labels.to_sentence : 'its disk'} (#{why}): refused."
      end
    end

    # A rebuild's replace of its own VM: why the new VM's disks aren't the old one's, or nil. The system disk is made
    # again from the image, with the same label and a size no smaller; each volume is attached again from its own file
    # at the unit it had, as the spike found the provider does (#142). Its network card has the static MAC address the
    # rebuild's file sets (mac), in ESXi's static range: the one the console assigned it, kept, or, at the first rebuild
    # of an instance whose MAC ESXi generated, a new one (owner, 2026-12-21). from: the old VM as recorded
    # (rebuild_identity), for a create that finishes the rebuild; else the replace's own before.
    def rebuild_refusal(change, mac, from = nil)
      before_values, after_values = change.fetch("change").values_at("before", "after").map(&:to_h)
      before = from ? Array(from["disks"]).map(&:to_h) : Array(before_values["disk"]).map(&:to_h)
      why = rebuild_disk_difference(before, Array(after_values["disk"]).map(&:to_h))
      return "The plan would rebuild #{vm_name(change)} with other disks (#{why}): refused." if why

      why = rebuild_mac_difference(mac, after_values) or return nil
      "The plan would rebuild #{vm_name(change)} without the static MAC address its file sets (#{why}): refused."
    end

    def rebuild_mac_difference(mac, after)
      card = Array(after["network_interface"]).first.to_h
      return "the rebuild's file sets none" if mac.blank?
      return "#{mac} isn't in ESXi's static range" unless Generated::InstanceFile::MAC_ADDRESS.match?(mac)
      return "its MAC address wouldn't be static" unless card["use_static_mac"] == true
      return "#{mac} would be #{card['mac_address'].presence || 'one not known before the apply'}" unless card["mac_address"] == mac

      nil
    end

    # Each VM the plan creates or updates with a static MAC address outside ESXi's static range: ESXi refuses one at
    # power-on ("conflicts with VMware reserved MACs"), so the VM wouldn't start.
    def static_mac_refusals
      changes.filter_map do |change|
        next unless change["mode"] == "managed" && change["type"] == "vsphere_virtual_machine"

        cards = Array(change.dig("change", "after").to_h["network_interface"]).map(&:to_h)
        wrong = cards.find { _1["use_static_mac"] == true && _1["mac_address"].is_a?(String) && !Generated::InstanceFile::MAC_ADDRESS.match?(_1["mac_address"]) } or next

        "The plan would give #{vm_name(change)} the static MAC address #{wrong['mac_address']}, outside ESXi's static range (00:50:56:00:00:00 to 00:50:56:3f:ff:ff), " \
          "so it wouldn't power on: refused."
      end
    end

    def left_off_refusal(change, name, path)
      before, after = change.values_at("before", "after").map { Array(_1.to_h["disk"]).map(&:to_h) }
      known = ->(disk) { attached?(disk) ? self.class.volume_path(disk["path"]) : disk["label"].to_s }
      kept = before.reject { attached?(_1) && known.(_1) == path }
      return "#{name} has #{before.size - kept.size} disks with #{path}, not one" unless before.size - kept.size == 1

      unknown = Array(change.dig("after_unknown", "disk"))
      return "The plan would leave #{name} with other disks than it has now" unless kept.map(&known) == after.map(&known) && kept.map(&known).uniq.size == kept.size

      kept.zip(after, unknown).each do |old, new, later|
        later = later.is_a?(Hash) ? later.select { marked?(_2) }.keys : []
        changed = (((old.keys | new.keys).reject { old[_1] == new[_1] }) | later) - BY_POSITION
        return "The plan would also change #{name}'s disk #{old['label']} (#{changed.sort.first(3).to_sentence})" if changed.any?
      end
      nil
    end

    def rebuild_disk_difference(before, after)
      old_system, new_system = [ before, after ].map { |disks| disks.reject { attached?(_1) } }
      return "#{old_system.size} system #{'disk'.pluralize(old_system.size)} before, #{new_system.size} after" unless old_system.size == 1 && new_system.size == 1

      old, new = old_system.first, new_system.first
      return "#{old['label'].inspect} relabelled #{new['label'].inspect}" if old["label"] != new["label"]
      return "#{old['label'].inspect}'s new size isn't known before the apply" unless new["size"].is_a?(Integer)
      return "#{old['label'].inspect} shrunk from #{old['size']} to #{new['size']} GB" if new["size"] < old["size"].to_i

      volumes = ->(disks) { disks.select { attached?(_1) }.to_h { [ self.class.volume_path(_1["path"]), _1.values_at("label", "unit_number") ] } }
      was, is = volumes.(before), volumes.(after)
      left = was.keys - is.keys
      return "#{left.first(3).to_sentence} would be left off" if left.any?
      added = is.keys - was.keys
      return "#{added.first(3).to_sentence} would be attached" if added.any?

      moved = was.find { |path, (label, unit)| is[path] != [ label, unit ] } or return nil
      path, (label, unit) = moved
      new_label, new_unit = is[path]
      return "#{label.inspect} (#{path}) relabelled #{new_label.inspect}" if label != new_label

      "#{label.inspect} would move from unit #{self.class.scsi_target(unit)} to #{self.class.scsi_target(new_unit)}"
    end

    # The VM's name as its module instance has it: the key of a for_each or count call, else the call's name.
    def vm_name(change)
      base, key, index = change["module_address"].to_s.match(ADDRESS)&.captures
      key || index || base || change["address"]
    end

    def attached?(disk) = disk["attach"] == true

    # Why two disk lists differ beyond a grow of the system disk or an added volume, or nil. after: [disk, its
    # after_unknown] pairs.
    def disk_difference(before, after)
      system = after.reject { attached?(_1.first) }
      system_difference(before.reject { attached?(_1) }, system.map(&:first), system.map(&:last)) ||
        volume_difference(before.select { attached?(_1) }, after.select { attached?(_1.first) })
    end

    # Whether Terraform matches the VM's disks by position: while it has ovf_deploy (one the console created from an
    # image), as hashicorp/vsphere 2.12.0 then skips DiskDiffOperation, which matches them by label.
    def matched_by_position?(change) = Array(change.dig("change", "after").to_h["ovf_deploy"]).any?

    # Whether a volume is added ahead of a disk such a VM has, or nil: the added one takes the uuid of the disk whose
    # place it has, and the apply changes that disk (diskApplyOperationCreateUpdate).
    def added_ahead(before, after)
      known = ->(disk) { attached?(disk) ? self.class.volume_path(disk["path"]) : disk["label"] }
      had, has = before.zip(after).find { |old, new| known.(old) != known.(new) }
      had && "#{has['label'].inspect} would be added ahead of #{had['label'].inspect}, and Terraform would change the wrong disk"
    end

    # The system disks': nil when every disk keeps its label and its other settings and none shrinks. A setting only
    # known after the apply (computed) is the provider's, not the change's.
    def system_difference(before, after, unknown)
      return "#{before.size} #{'disk'.pluralize(before.size)} before, #{after.size} after" unless before.size == after.size

      before.zip(after).each_with_index do |(old, new), i|
        return "#{old['label'].inspect} relabelled #{new['label'].inspect}" if old["label"] != new["label"]
        return "#{old['label'].inspect}'s new size isn't known before the apply" unless new["size"].is_a?(Integer)
        return "#{old['label'].inspect} shrunk from #{old['size']} to #{new['size']} GB" if new["size"] < old["size"].to_i

        others = changed_settings(old, new, unknown[i])
        return "#{old['label'].inspect}'s #{others.first(3).to_sentence} would change" if others.any?
      end
      nil
    end

    # The attached volumes': each keeps its label, its unit and its other settings, and none is detached. Its size
    # is its vsphere_virtual_disk's, which grows on its own. A volume only in after is one added or attached.
    def volume_difference(before, after)
      found = after.to_h { |disk, unknown| [ self.class.volume_path(disk["path"]), [ disk, unknown ] ] }
      before.each do |old|
        path = self.class.volume_path(old["path"])
        new, unknown = found[path]
        return "#{old['label'].inspect} (#{path}) would be detached" if new.nil?
        return "#{old['label'].inspect} relabelled #{new['label'].inspect}" if old["label"] != new["label"]
        if old["unit_number"] != new["unit_number"]
          return "#{old['label'].inspect} would move from unit #{self.class.scsi_target(old['unit_number'])} to #{self.class.scsi_target(new['unit_number'])}"
        end

        others = changed_settings(old, new, unknown) - [ "size" ]
        return "#{old['label'].inspect}'s #{others.first(3).to_sentence} would change" if others.any?
      end
      nil
    end

    def changed_settings(old, new, unknown)
      computed = unknown.is_a?(Hash) ? unknown.select { _2 == true }.keys : []
      ((old.keys | new.keys) - [ "size", *computed ]).select { old[_1] != new[_1] }.sort
    end

    # Each volume's own file, a vsphere_virtual_disk: created, or grown in place beyond the size vSphere has, and nothing
    # else, unless the change is its Delete.
    def volume_refusals(deleting, growing)
      changes.filter_map do |change|
        next unless change["mode"] == "managed" && change["type"] == "vsphere_virtual_disk"

        actions = change.dig("change", "actions")
        before, after = change.fetch("change").values_at("before", "after").map(&:to_h)
        path = self.class.volume_path(before["vmdk_path"] || after["vmdk_path"])
        next "The plan would replace volume #{path}, deleting its data: refused." if actions.include?("create") && actions.include?("delete")
        next delete_refusal(path, deleting) if actions == %w[delete]
        next recreate_refusal(change["address"], path) if actions == %w[create]
        next unless actions == %w[update]

        volume_update_refusal(path, before, after, change.dig("change", "after_unknown"), powers_off: growing.include?(path))
      end
    end

    # A volume's own Delete only, and never while a VM has its file, whatever the plan does to that VM: Terraform destroys
    # the file before it updates the VM that depended on it (DestroyEdgeTransformer, docs/destroying.md in its source), so
    # the file would go from under the VM (VOLUME-DELETE-ATTACHED).
    def delete_refusal(path, deleting)
      return "The plan would delete volume #{path}, which this change doesn't ask for: refused." unless deleting.include?(path)

      on = holding(path)
      "The plan would delete volume #{path} while it is attached to #{on.to_sentence}: refused." if on.any?
    end

    # Every VM with a disk of that file, attached as a volume or not, in the refreshed state or before a change of it,
    # wherever it is declared: in the root, a module or one inside it.
    def holding(path)
      state = managed_in_state.map { |mod, resource| [ { "module_address" => mod, **resource.slice("type", "address") }, resource["values"] ] }
      changed = changes.map { [ _1, _1.dig("change", "before") ] }
      held = [ *state, *changed ].select do |resource, values|
        resource["type"] == "vsphere_virtual_machine" && Array(values.to_h["disk"]).any? { self.class.volume_path(_1.to_h["path"]) == path }
      end
      held.map { |resource, _| vm_name(resource) }.uniq.sort
    end

    # Each managed resource in the refreshed state the plan started from, with its module's address (nil in the root).
    def managed_in_state
      walk = ->(mod) { Array(mod["resources"]).select { _1["mode"] == "managed" }.map { [ mod["address"], _1 ] } + Array(mod["child_modules"]).flat_map(&walk) }
      walk.(@plan.dig("prior_state", "values", "root_module") || {})
    end

    # A volume's file created at an address that refresh found gone (resource_drift: deleted outside Terraform) or that the
    # state still holds: a new empty disk in place of one whose data is gone or moved, never made without a look first.
    def recreate_refusal(address, path)
      gone = Array(@plan["resource_drift"]).any? { _1["address"] == address && _1.dig("change", "actions") == %w[delete] }
      return nil unless gone || root_disks(@plan.dig("prior_state", "values", "root_module")).key?(address)

      "The plan would create volume #{path} again, but it was deleted or moved outside Terraform: a new empty disk would take its place. Refused."
    end

    # A grow is checked against the size vSphere has, never state's alone (VOLUMES-SPIKE quirk 1): a grow to a size the
    # file already has would plan as an extend that can't happen, and a grow that failed leaves state larger than the
    # file. When the volume isn't attached, vSphere's size isn't in the plan; the worker reads it (VOLUME-DISKS).
    #
    # A grow of a volume attached to an instance that isn't powered off is refused, but the worker's own Grow
    # (powers_off), which powers it off for the apply: else ESXi would refuse it on the lock, and state would record it.
    def volume_update_refusal(path, before, after, unknown, powers_off: false)
      return "The plan would change volume #{path}, but its new size isn't known before the apply: refused." unless after["size"].is_a?(Integer)

      attached = attached_volumes[path] || {}
      real = attached[:size]
      if after["size"] < before["size"].to_i
        vsphere = real && real != before["size"] ? " (vSphere has it at #{real} GB)" : ""
        return "The plan would shrink volume #{path} from #{before['size']} to #{after['size']} GB#{vsphere}: refused."
      end

      others = changed_settings(before, after, unknown)
      return "The plan would change volume #{path}'s #{others.first(3).to_sentence}: refused." if others.any?
      return nil if attached.empty? || after["size"] == before["size"]

      if real && after["size"] <= real
        return "The plan would grow volume #{path} to #{after['size']} GB, but vSphere has it at #{real} GB already (Terraform's state records " \
               "#{before['size']} GB): grow it beyond #{real} GB. Refused."
      end
      return nil if attached[:power_state] == "off" || powers_off

      "The plan would grow volume #{path} while #{attached[:instance]} isn't powered off: ESXi locks the disk of a running instance, " \
        "and only the volume's own Grow powers it off for one. Refused."
    end

    # path => { instance:, size:, unit:, power_state: } for each volume attached to a VM, from the refreshed state the plan started
    # from. size: nil when the VM's disk has none or 0, as hashicorp/vsphere 2.12.0 leaves an attached one's
    # (DiskSubresource.Read sets it only for a disk that isn't attached); the worker reads it from vSphere (VolumeSize).
    def attached_volumes
      @attached_volumes ||= observed.each_with_object({}) do |(address, resources), found|
        Array(resources.dig("vsphere_virtual_machine", "disk")).map(&:to_h).select { attached?(_1) }.each do |disk|
          base, key, index = address.match(ADDRESS)&.captures
          found[self.class.volume_path(disk["path"])] = { instance: key || index || base, size: (disk["size"] if disk["size"].to_i.positive?), unit: self.class.scsi_target(disk["unit_number"]),
                                                          power_state: resources.dig("vsphere_virtual_machine", "power_state") }
        end
      end
    end

    # address => values of the root module's vsphere_virtual_disk resources in a state or the planned values.
    def root_disks(mod) = Array(mod.to_h["resources"]).select { _1["mode"] == "managed" && _1["type"] == "vsphere_virtual_disk" }.to_h { [ _1["address"], _1["values"].to_h ] }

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
                   network: (network(base) if plain?(base, key || index)), rail: (rail(base) if plain?(base, key || index)), declared: (declared(base) if plain?(base, key || index)),
                   disk_label: disks.first&.fetch("label", nil).presence, disk_count: (disks.size if vm.key?("disk")),
                   mac_address: self.class.mac_address(vm))
    end

    def plain?(base, key) = key.nil? && vm_calls.key?(base) && !indexed?(vm_calls.fetch(base))

    # The port group the call's network_id names, from the references Terraform lists for it.
    def network(base)
      return Generated::InstanceFile::TENANT if rail(base)

      Array(vm_calls.fetch(base).dig("expressions", "network_id", "references")).filter_map { NETWORK_REFERENCE.match(_1)&.captures&.compact&.first }.first
    end

    # The call's arguments as InstanceFile's values, or nil when one it needs isn't a literal: a file from before
    # VM-DNS-ZONE, whose zone was a variable, has none. image_ovf, dns_name and disk_label (a file from before VM-ONE-SHAPE
    # has none) are left out when the call doesn't set them.
    def rail(base) = Array(vm_calls.fetch(base).dig("expressions", "network_id", "references")).filter_map { _1[RAIL_REFERENCE, 1] }.first

    def declared(base)
      expressions = vm_calls.fetch(base)["expressions"].to_h
      literal = ->(key) { expressions.dig(key, "constant_value") }
      values = { "name" => literal.("name"), "network" => network(base), "num_cpus" => literal.("num_cpus"), "memory_mb" => literal.("memory"),
                 "disk_gb" => literal.("disk_gb"), "guest_id" => literal.("guest_id"), "dns_zone" => literal.("dns_zone") }
      return nil if values.values.any?(&:nil?)

      # fleet_agent: a file written before FLEET-AGENT-SERVICE has it, and is rendered with it again.
      agent = literal.("fleet_agent")
      volumes = declared_volumes(expressions)
      return nil if volumes == :unreadable

      values.merge("dns_name" => literal.("dns_name"), "image_ovf" => literal.("ovf_path"), "disk_label" => literal.("disk_label"),
                   "fleet_agent" => ([ true, false ].include?(agent) ? agent : nil), "disk_uuid" => (true if literal.("enable_disk_uuid") == true),
                   "volumes" => volumes, "rebuild" => (literal.("rebuild") if literal.("rebuild").is_a?(String)),
                   "mac_address" => (literal.("mac_address") if literal.("mac_address").is_a?(String)), "rail" => rail(base)).compact
    end

    # The call's volumes as InstanceFile's values (VOLUME-DISKS): nil for a call without any, :unreadable when they aren't
    # in the generated form. Units are literals; each path is a reference to a root vsphere_virtual_disk, whose size and
    # vmdk_path are.
    def declared_volumes(expressions)
      return nil unless expressions.key?("volume_units") || expressions.key?("volume_paths")

      units = expressions.dig("volume_units", "constant_value")
      return :unreadable unless units.is_a?(Hash)

      referenced = Array(expressions.dig("volume_paths", "references"))
      disks = configured_disks.select { referenced.include?(_1["address"]) }
      volumes = units.sort_by { _2.to_i }.map do |name, unit|
        disk = disks.find { File.basename(_1.dig("expressions", "vmdk_path", "constant_value").to_s) == "#{name}.vmdk" } or return :unreadable
        made = { "create_directories" => false } if disk.dig("expressions", "create_directories", "constant_value") == false
        { "name" => name, "size_gb" => disk.dig("expressions", "size", "constant_value"), "unit" => unit, "path" => disk.dig("expressions", "vmdk_path", "constant_value"), **made.to_h }
      end
      volumes.presence
    end

    # vsphere_virtual_disk address => the plain vm module call whose volume_paths references it, in git.
    def attaching_calls
      @attaching_calls ||= vm_calls.reject { |_, call| indexed?(call) }.each_with_object({}) do |(name, call), found|
        Array(call.dig("expressions", "volume_paths", "references")).grep(/\Avsphere_virtual_disk\.[^.]+\z/).each { found[_1] = name }
      end
    end

    # A volume's setting as git declares it, or nil.
    def declared_disk(address, key) = configured_disks.find { _1["address"] == address }&.dig("expressions", key, "constant_value")

    # The root's vsphere_virtual_disk resources as git declares them.
    def configured_disks = Array(@plan.dig("configuration", "root_module", "resources")).select { _1["mode"] == "managed" && _1["type"] == "vsphere_virtual_disk" }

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
      actions = changes.select { _1["module_address"] == address && !self.class.marker_create?(_1) }.map { _1.dig("change", "actions") } - [ [ "forget" ], [ "no-op" ] ]
      return "no-op" if actions.empty?
      return "replace" if actions.any? { _1.include?("create") && _1.include?("delete") }
      return "delete" if actions.any? { _1 == [ "delete" ] }
      return "create" if actions.any? { _1 == [ "create" ] }

      "update"
    end
  end
end
