require "rails_helper"

# Reading a project's plan for its instances (P1-IMPORT), from `terraform show -json`.
RSpec.describe Runs::TerraformPlan do
  let(:plan) { described_class.parse(file_fixture("plan_fleet.json").read) }

  it "lists each vm module in git or state, with what vSphere reports and what the plan would do" do
    expect(plan.instances.map(&:to_h)).to eq([
      { name: "fleet", address: "module.fleet", in_git: true, in_state: true, planned_action: "no-op", power_state: "on", num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21", dns_name: "fleet-vm.example.net", guest_id: "debian11_64Guest", drift: [], ovf_path: nil, network: nil, declared: nil,
        disk_label: "disk0", disk_count: 1, mac_address: nil, rail: nil },
      { name: "newbox", address: "module.newbox", in_git: true, in_state: false, planned_action: "create", power_state: nil, num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: nil, dns_name: nil, guest_id: "otherLinux64Guest", drift: [], ovf_path: nil, network: nil, declared: nil,
        disk_label: nil, disk_count: 1, mac_address: nil, rail: nil },
      { name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, planned_action: "update", power_state: "off", num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.22", dns_name: "sandbox-vm.example.net", guest_id: "debian11_64Guest", drift: [], ovf_path: nil, network: nil, declared: nil,
        disk_label: "disk0", disk_count: 1, mac_address: nil, rail: nil }
    ])
  end

  it "reads the rail an instance's file puts it on (RAILS-CREATE)" do
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    call = json.dig("configuration", "root_module", "module_calls", "fleet")
    (call["expressions"] ||= {})["network_id"] = { "references" => %w[module.placement.rail_network_ids.private module.placement.rail_network_ids module.placement] }
    expect(described_class.new(json).instances.find { _1.name == "fleet" }).to have_attributes(rail: "private", network: Generated::InstanceFile::TENANT)
  end

  it "records a VM's MAC address as state holds it, which a rebuild pins (VOLUME-REBUILD)" do
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    vm = json.dig("prior_state", "values", "root_module", "child_modules").find { _1["address"] == "module.fleet" }["resources"].find { _1["type"] == "vsphere_virtual_machine" }
    vm["values"]["network_interface"] = [ { "mac_address" => "00:0c:29:aa:bb:cc", "use_static_mac" => false } ]
    expect(described_class.new(json).instances.find { _1.name == "fleet" }.mac_address).to eq("00:0c:29:aa:bb:cc")
  end

  it "sums up the plan as Terraform does, counting resources and ignoring reads" do
    expect(plan.summary).to eq("2 to add, 1 to change, 0 to destroy.")
    expect(described_class.new({}).summary).to eq("No changes.")
    replace = { "resource_changes" => [ { "module_address" => "module.a", "change" => { "actions" => %w[delete create] } } ] }
    expect(described_class.new(replace).summary).to eq("1 to add, 0 to change, 1 to destroy.")
  end

  it "takes the strongest action on a module's resources" do
    changes = ->(*actions) { { "resource_changes" => actions.map { { "module_address" => "module.a", "change" => { "actions" => _1 } } } } }
    action = ->(json) { described_class.new(json.merge("configuration" => { "root_module" => { "module_calls" => { "a" => { "source" => "../../modules/vm" } } } })).instances.sole.planned_action }
    expect(action.(changes.([ "update" ], %w[delete create]))).to eq("replace")
    expect(action.(changes.([ "update" ], [ "delete" ]))).to eq("delete")
    expect(action.(changes.([ "update" ]))).to eq("update")
    expect(action.(changes.([ "forget" ], [ "no-op" ]))).to eq("no-op") # a re-import changes nothing in vSphere (R103-6)
  end

  it "records the OVA a VM was created from, as state holds it, or will be, as the plan does (P3-PROMOTE)" do
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    vm = json.dig("prior_state", "values", "root_module", "child_modules").find { _1["address"] == "module.fleet" }["resources"].find { _1["type"] == "vsphere_virtual_machine" }
    vm["values"]["ovf_deploy"] = [ { "local_ovf_path" => "/rails/storage/images/debian13-2026-w48/debian13-2026-w48.ova" } ]
    expect(described_class.new(json).instances.find { _1.name == "fleet" }.ovf_path).to eq("/rails/storage/images/debian13-2026-w48/debian13-2026-w48.ova")
    planned = json.dig("planned_values", "root_module", "child_modules").find { _1["address"] == "module.newbox" }["resources"].find { _1["type"] == "vsphere_virtual_machine" }
    planned["values"]["ovf_deploy"] = [ { "local_ovf_path" => "/rails/storage/images/debian13-2026-w49/debian13-2026-w49.ova" } ]
    expect(described_class.new(json).instances.find { _1.name == "newbox" }.ovf_path).to eq("/rails/storage/images/debian13-2026-w49/debian13-2026-w49.ova") # not created yet (R114-2)
  end

  it "reads only calls to the one modules/vm as instance files; a VM state holds still counts, whatever its call was (VM-ONE-SHAPE)" do
    json = { "configuration" => { "root_module" => { "module_calls" => {
      "fleet" => { "source" => "../../modules/vm", "expressions" => { "fleet_agent" => { "constant_value" => true } } },
      "old" => { "source" => "../../modules/vm/imported" }
    } } } }
    expect(described_class.new(json).instances.sole).to have_attributes(name: "fleet", in_git: true, disk_label: nil, disk_count: nil)
    json["prior_state"] = { "values" => { "root_module" => { "child_modules" => [
      { "address" => "module.old", "resources" => [ { "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => { "disk" => [ { "label" => "Hard disk 1" }, { "label" => "Hard disk 2" } ] } } ] }
    ] } } }
    expect(described_class.new(json).instances.find { _1.name == "old" }).to have_attributes(in_git: false, in_state: true, disk_label: "Hard disk 1", disk_count: 2)
  end

  # The disk check over plans shaped as the VM-ONE-SHAPE spike recorded them on the ESXi host (#239, its results
  # comment): the inspect.sh summaries of steps 3, 5 and 7, rebuilt here, since the raw plan JSON stays on the owner's
  # laptop. UUIDs as the spike's.
  describe "the disk check (VM-ONE-SHAPE)" do
    def disk(label, size, uuid = "6000C29e-2adf-fea2-f0a1-65434df9cd9a", **more)
      { "label" => label, "size" => size, "uuid" => uuid, "unit_number" => 0, "thin_provisioned" => true, "io_share_count" => 1000, "keep_on_remove" => false, **more }
    end

    def vm_update(name, before, after, unknown: nil, actions: %w[update])
      { "address" => "module.#{name}.vsphere_virtual_machine.this", "module_address" => "module.#{name}", "mode" => "managed", "type" => "vsphere_virtual_machine",
        "change" => { "actions" => actions, "before" => { "num_cpus" => 2, "disk" => before }, "after" => { "num_cpus" => 2, "disk" => after },
                      "after_unknown" => { "disk" => unknown || after.map { {} } } } }
    end

    def refusals(*changes) = described_class.new({ "resource_changes" => changes }).disk_refusals

    it "lets a disk grow in place on its own label, for a created VM and an imported one (spike step 3)" do
      created = vm_update("shape-created", [ disk("disk0", 20, "6000C292-43dc-96e5-e0d3-8277fbdc5b32") ], [ disk("disk0", 22, "6000C292-43dc-96e5-e0d3-8277fbdc5b32") ])
      imported = vm_update("shape-imported", [ disk("Hard disk 1", 10) ], [ disk("Hard disk 1", 12) ])
      unchanged = vm_update("sandbox", [ disk("Hard disk 1", 20) ], [ disk("Hard disk 1", 20) ])
      computed = vm_update("lb", [ disk("Hard disk 1", 20) ], [ disk("Hard disk 1", 30, nil) ], unknown: [ { "uuid" => true } ])
      expect(refusals(created, imported, unchanged, computed)).to eq([])
    end

    it "refuses a relabel, a deleted or added disk and a shrink, each in words (spike steps 5 and 7)" do
      relabel = vm_update("shape-created", [ disk("disk0", 22) ], [ disk("Hard disk 1", 22) ])
      replaced = vm_update("sandbox", [ disk("Hard disk 1", 12) ], [ disk("<deleted>", 12), disk("disk0", 12, nil) ], unknown: [ {}, { "uuid" => true } ])
      shrink = vm_update("lb", [ disk("Hard disk 1", 22) ], [ disk("Hard disk 1", 20) ])
      unknown_size = vm_update("fleet", [ disk("Hard disk 1", 22) ], [ disk("Hard disk 1", nil) ], unknown: [ { "size" => true } ])
      removed = vm_update("console", [ disk("Hard disk 1", 60), disk("Hard disk 2", 10) ], [ disk("Hard disk 1", 60) ])
      other = vm_update("security", [ disk("Hard disk 1", 20) ], [ disk("Hard disk 1", 20, keep_on_remove: true, thin_provisioned: false) ])
      expect(refusals(relabel, replaced, shrink, unknown_size, removed, other)).to eq([
        %(The plan would change shape-created's disks beyond growing disk0 ("disk0" relabelled "Hard disk 1"): refused.),
        "The plan would change sandbox's disks beyond growing Hard disk 1 (1 disk before, 2 after): refused.",
        %(The plan would change lb's disks beyond growing Hard disk 1 ("Hard disk 1" shrunk from 22 to 20 GB): refused.),
        %(The plan would change fleet's disks beyond growing Hard disk 1 ("Hard disk 1"'s new size isn't known before the apply): refused.),
        "The plan would change console's disks beyond growing Hard disk 1 and Hard disk 2 (2 disks before, 1 after): refused.",
        %(The plan would change security's disks beyond growing Hard disk 1 ("Hard disk 1"'s keep_on_remove and thin_provisioned would change): refused.)
      ])
    end

    it "refuses a replace of any VM, which deletes its disks, but leaves a delete alone (a retire's)" do
      replace = vm_update("sandbox", [ disk("Hard disk 1", 20) ], [ disk("Hard disk 1", 20) ], actions: %w[delete create])
      before = vm_update("lb", [ disk("Hard disk 1", 20) ], [ disk("Hard disk 1", 20) ], actions: %w[create delete])
      delete = vm_update("fleet", [ disk("Hard disk 1", 20) ], [], actions: %w[delete])
      expect(refusals(replace, before, delete)).to eq([ "The plan would replace sandbox, deleting its disks: refused.", "The plan would replace lb, deleting its disks: refused." ])
    end

    it "looks only at VMs' in-place updates and replaces: a create, a record and a for_each key's VM by its key" do
      create = vm_update("newbox", [], [ disk("disk0", 20) ], actions: %w[create])
      record = { "address" => "module.lb.cloudflare_record.this[0]", "module_address" => "module.lb", "mode" => "managed", "type" => "cloudflare_record",
                 "change" => { "actions" => %w[update], "before" => { "disk" => [] }, "after" => { "disk" => [ 1 ] } } }
      keyed = vm_update('spike["spike-01"]', [ disk("disk0", 60) ], [ disk("Hard disk 1", 60) ])
      expect(refusals(create, record, keyed)).to eq([ %(The plan would change spike-01's disks beyond growing disk0 ("disk0" relabelled "Hard disk 1"): refused.) ])
      bare = vm_update("bare", [ { "size" => 20 } ], [ { "size" => 10 } ]).merge("module_address" => nil, "address" => "vsphere_virtual_machine.bare")
      expect(refusals(bare)).to eq([ %(The plan would change vsphere_virtual_machine.bare's disks beyond growing its disk (nil shrunk from 20 to 10 GB): refused.) ])
    end

    it "is every root's in a combined plan" do
      grow = described_class.new({ "resource_changes" => [ vm_update("a", [ disk("disk0", 20) ], [ disk("disk0", 10) ]) ] })
      expect(Runs::CombinedPlan.new("x" => grow, "y" => described_class.new({})).disk_refusals.size).to eq(1)
    end
  end

  it "lists a for_each or count call's instances by key, not the call itself (R76-3)" do
    vm = ->(address, name) { { "address" => address, "resources" => [ { "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => { "name" => name, "power_state" => "on" } } ] } }
    json = {
      "configuration" => { "root_module" => { "module_calls" => {
        "spike" => { "source" => "../../modules/vm", "for_each_expression" => {}, "expressions" => { "fleet_agent" => { "constant_value" => true } } }, "pair" => { "source" => "../../modules/vm", "count_expression" => {} },
        "idle" => { "source" => "../../modules/vm", "for_each_expression" => {} } } } },
      "prior_state" => { "values" => { "root_module" => { "child_modules" => [ vm.('module.spike["spike-01"]', "spike-01"), vm.("module.pair[0]", "pair-0") ] } } },
      "resource_changes" => [
        { "module_address" => 'module.spike["spike-02"]', "change" => { "actions" => [ "create" ] } },
        { "module_address" => "module.pair[0]", "change" => { "actions" => [ "delete" ] } }
      ]
    }
    found = described_class.new(json).instances.to_h { [ _1.name, _1.to_h.slice(:address, :in_git, :in_state, :planned_action) ] }
    expect(found).to eq(
      "0" => { address: "module.pair[0]", in_git: false, in_state: true, planned_action: "delete" },
      "spike-01" => { address: 'module.spike["spike-01"]', in_git: true, in_state: true, planned_action: "no-op" },
      "spike-02" => { address: 'module.spike["spike-02"]', in_git: true, in_state: false, planned_action: "create" }
    )
  end

  it "counts imports, forgets and output-only changes in its summary (R76-13)" do
    imported = { "resource_changes" => [ { "module_address" => "module.a", "change" => { "actions" => [ "no-op" ], "importing" => { "id" => "x" } } },
                                         { "module_address" => "module.b", "change" => { "actions" => [ "forget" ] } } ] }
    expect(described_class.new(imported).summary).to eq("1 to import, 0 to add, 0 to change, 0 to destroy, 1 to forget.")
    expect(described_class.new("output_changes" => { "ip" => { "actions" => [ "update" ] } }).summary).to eq("Changes to outputs only.")
    expect(described_class.new("output_changes" => { "ip" => { "actions" => [ "no-op" ] } }).summary).to eq("No changes.")
  end

  it "never takes a Docker bridge's address for the instance's, as modules/vm's record doesn't (VM-GUEST-ADDRESS)" do
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    json["prior_state"]["values"]["root_module"]["child_modules"].first["resources"].first["values"]
      .merge!("default_ip_address" => "172.18.0.1", "guest_ip_addresses" => [ "172.18.0.1", "fe80::1", "192.0.2.21" ])
    expect(described_class.new(json).instances.index_by(&:name)["fleet"].ipv4).to eq("192.0.2.21")
  end

  it "keeps an instance that state holds but git no longer declares, and copes with an empty IP" do
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    json["configuration"]["root_module"]["module_calls"].delete("sandbox")
    json["prior_state"]["values"]["root_module"]["child_modules"].first["resources"].first["values"]["default_ip_address"] = ""
    instances = described_class.new(json).instances.index_by(&:name)
    expect(instances["sandbox"]).to have_attributes(in_git: false, in_state: true)
    expect(instances["fleet"].ipv4).to be_nil
  end

  # Each setting the provider restarts a VM for, changed alone. A value a setting can't have is as good as any here.
  it "needs the VM off when an update changes anything the provider shuts it down for" do
    plan = ->(before, after) { plan_of(planned("module.web.vsphere_virtual_machine.this", "update", before:, after:)) }
    base = old_vm("web", volumes: %w[volumes/web/data.vmdk])
    changed = lambda do |setting|
      base.deep_dup.tap do |vm|
        list, key = setting.split("[].")
        key ? vm[list].last[key] = "other" : vm[setting] = { "extra_config" => { "guestinfo.a" => "b" }, "vapp" => [ { "properties" => { "a" => "b" } } ], "pci_device_id" => %w[00:01.0] }.fetch(setting, "other")
      end
    end
    Runs::PlanSettings::RESTARTS.fetch("vsphere_virtual_machine").each do |setting|
      expect(plan.(base, changed.(setting))).to have_attributes(power_off?: true, powering_off: %w[web]), setting
      expect(plan.(changed.(setting), base).power_off?).to be(true), setting # back, as after a change by hand
    end
    expect(plan.(base, base.merge("name" => "shop", "annotation" => "x", "reboot_required" => true)).power_off?).to be(true)
  end

  it "needs it on for the rest: another name, a bigger system disk, a volume added or taken off, a card's network" do
    path = "volumes/web/data.vmdk"
    plan = ->(before, after) { plan_of(planned("module.web.vsphere_virtual_machine.this", "update", before:, after:)).power_off? }
    base = old_vm("web", volumes: [ path ])
    card = base.deep_dup.tap { _1["network_interface"][0]["network_id"] = "net-2" }
    [ base.merge("name" => "shop"), base.merge("memory_limit" => 4096), card, old_vm("web", disk: 60, volumes: [ path ]), old_vm("web", volumes: [ path, "volumes/web/logs.vmdk" ]), old_vm("web", enable_disk_uuid: true) ]
      .each_with_index { |after, i| expect(plan.(base, after)).to be(false), i.to_s }
    unset = { "firmware" => "", "nested_hv_enabled" => false, "scsi_controller_count" => 0, "extra_config" => {}, "vapp" => [] }
    expect(plan.(base.merge(unset), base.merge(unset.transform_values { nil }).merge("name" => "shop"))).to be(false)
    later = plan_of(planned("module.web.vsphere_virtual_machine.this", "update", before: base.except("hv_mode"), after: base.except("hv_mode"), unknown: { "hv_mode" => true }))
    expect(later.power_off?).to be(true) # not known, so asked
    gone = base.deep_dup.tap { _1["network_interface"] = [] }
    expect(plan.(base, gone)).to be(true)
  end

  it "needs the VM off when an update changes its vCPU or memory, and not when it is made or replaced (FR-2.3)" do
    vm = ->(actions, before, after, type: "vsphere_virtual_machine") { described_class.new({ "resource_changes" => [ { "type" => type, "change" => { "actions" => actions, "before" => before, "after" => after } } ] }) }
    expect(vm.([ "update" ], { "num_cpus" => 1, "memory" => 2048, "disk" => [ 40 ] }, { "num_cpus" => 2, "memory" => 2048 }).power_off?).to be(true)
    expect(vm.([ "update" ], { "num_cpus" => 1, "memory" => 2048 }, { "num_cpus" => 1, "memory" => 4096 }).power_off?).to be(true)
    expect(vm.([ "update" ], { "num_cpus" => 1, "memory" => 2048, "disk" => [ 40 ] }, { "num_cpus" => 1, "memory" => 2048, "disk" => [ 60 ] }).power_off?).to be(false)
    expect(vm.([ "create" ], nil, { "num_cpus" => 2 }).power_off?).to be(false)
    # A replace destroys the VM instead: refused for a resize by the job's plan check, not confirmed here (review R91-2).
    expect(vm.(%w[delete create], { "num_cpus" => 1 }, { "num_cpus" => 2 }).power_off?).to be(false)
    expect(vm.([ "update" ], { "num_cpus" => 1 }, { "num_cpus" => 2 }, type: "cloudflare_dns_record").power_off?).to be(false)
    expect(plan.power_off?).to be(false)
  end

  # Volumes (ADR 0017, VOLUME-DISKS), in plans shaped as the volumes spike recorded them on the ESXi host (#142): each a
  # root vsphere_virtual_disk, attached to its VM as a disk with attach set, matched by its file.
  describe "volumes (VOLUME-DISKS)" do
    def system(size = 20) = { "label" => "disk0", "size" => size, "unit_number" => 0, "io_share_count" => 1000, "attach" => false, "uuid" => "6000C29e-0001" }

    def volume(name = "data", size: 10, unit: 1, path: "volumes/web/#{name}.vmdk", **more)
      { "label" => "volume-#{name}", "size" => size, "unit_number" => unit, "io_share_count" => 1000, "attach" => true, "path" => path, "uuid" => "6000C29e-#{unit}", **more }
    end

    def file(name = "data", size = 10, origin: "web") = { "address" => "vsphere_virtual_disk.#{origin}_#{name}", "mode" => "managed", "type" => "vsphere_virtual_disk",
                                                         "values" => { "vmdk_path" => "volumes/#{origin}/#{name}.vmdk", "size" => size, "type" => "thin" } }

    # A VM web in state with disks, the root's volume files in state and planned, and the changes.
    def plan_with(disks: [ system, volume ], files: [ file ], planned: files, changes: [], power_state: "off", drift: [])
      vm = { "address" => "module.web.vsphere_virtual_machine.this", "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => { "name" => "web", "disk" => disks, "power_state" => power_state } }
      described_class.new({ "prior_state" => { "values" => { "root_module" => { "resources" => files, "child_modules" => [ { "address" => "module.web", "resources" => [ vm ] } ] } } },
                            "planned_values" => { "root_module" => { "resources" => planned } }, "resource_changes" => changes, "resource_drift" => drift })
    end

    def disk_change(name, actions, before, after, unknown: {}, origin: "web")
      { "address" => "vsphere_virtual_disk.#{origin}_#{name}", "mode" => "managed", "type" => "vsphere_virtual_disk",
        "change" => { "actions" => actions, "before" => before, "after" => after, "after_unknown" => unknown } }
    end

    def vm_change(before, after, unknown: after.map { {} }, **settings)
      { "address" => "module.web.vsphere_virtual_machine.this", "module_address" => "module.web", "mode" => "managed", "type" => "vsphere_virtual_machine",
        "change" => { "actions" => %w[update], "before" => { "disk" => before, **settings.transform_keys(&:to_s).transform_values(&:first) },
                      "after" => { "disk" => after, **settings.transform_keys(&:to_s).transform_values(&:last) }, "after_unknown" => { "disk" => unknown } } }
    end

    def grow(from, to, path: "volumes/web/data.vmdk") = disk_change("data", %w[update], { "vmdk_path" => path, "size" => from, "type" => "thin" }, { "vmdk_path" => path, "size" => to, "type" => "thin" })

    it "lists each volume with the size state records, the size vSphere has through the VM it is attached to, and the planned one" do
      stale = plan_with(disks: [ system, volume(size: 8), volume("logs", unit: 2, path: "[datastore1] volumes/old-web/logs.vmdk") ],
                        files: [ file("data", 9), file("logs", 5, origin: "old-web"), file("spare", 3) ],
                        planned: [ file("data", 12), file("logs", 5, origin: "old-web"), file("new", 2) ],
                        changes: [ grow(9, 12), disk_change("spare", %w[delete], file("spare", 3)["values"], nil), disk_change("new", %w[create], nil, file("new", 2)["values"]) ])
      expect(stale.volumes.map(&:to_h)).to eq([
        { address: "vsphere_virtual_disk.old-web_logs", path: "volumes/old-web/logs.vmdk", recorded_gb: 5, real_gb: 10, planned_gb: 5, actions: %w[no-op], instance: "web", unit_number: 2, declared_gb: nil, declared_by: nil, create_directories: nil },
        { address: "vsphere_virtual_disk.web_data", path: "volumes/web/data.vmdk", recorded_gb: 9, real_gb: 8, planned_gb: 12, actions: %w[update], instance: "web", unit_number: 1, declared_gb: nil, declared_by: nil, create_directories: nil },
        { address: "vsphere_virtual_disk.web_new", path: "volumes/web/new.vmdk", recorded_gb: nil, real_gb: nil, planned_gb: 2, actions: %w[create], instance: nil, unit_number: nil, declared_gb: nil, declared_by: nil, create_directories: nil },
        { address: "vsphere_virtual_disk.web_spare", path: "volumes/web/spare.vmdk", recorded_gb: 3, real_gb: nil, planned_gb: nil, actions: %w[delete], instance: nil, unit_number: nil, declared_gb: nil, declared_by: nil, create_directories: nil }
      ])
      expect(stale.volumes.map(&:stale?)).to eq([ true, true, false, false ]) # a grow that failed on the lock left state ahead (spike quirk 1)
      expect(described_class.new({}).volumes).to eq([])
    end

    it "gives each volume's size as git declares it and the instance whose module call attaches it, none for one declared alone (part 2)" do
      json = plan_with.instance_variable_get(:@plan)
      literal = ->(value) { { "constant_value" => value } }
      json["configuration"] = { "root_module" => {
        "module_calls" => { "web" => { "source" => "../../modules/vm", "expressions" => { "volume_paths" => { "references" => %w[vsphere_virtual_disk.web_data.vmdk_path vsphere_virtual_disk.web_data] } } },
                            "pool" => { "source" => "../../modules/vm", "for_each_expression" => {}, "expressions" => { "volume_paths" => { "references" => %w[vsphere_virtual_disk.web_kept] } } } },
        "resources" => [ { "address" => "vsphere_virtual_disk.web_data", "mode" => "managed", "type" => "vsphere_virtual_disk", "expressions" => { "size" => literal.(10) } },
                         { "address" => "vsphere_virtual_disk.web_kept", "mode" => "managed", "type" => "vsphere_virtual_disk", "expressions" => { "size" => literal.(4) } } ]
      } }
      json["prior_state"]["values"]["root_module"]["resources"] << file("kept", 4)
      found = described_class.new(json).volumes.to_h { [ _1.address, _1.to_h.slice(:declared_gb, :declared_by) ] }
      expect(found).to eq("vsphere_virtual_disk.web_data" => { declared_gb: 10, declared_by: "web" }, "vsphere_virtual_disk.web_kept" => { declared_gb: 4, declared_by: nil })
    end

    # Whether Terraform makes a volume's folder is the volume's own for good: the provider replaces the disk when it changes.
    it "reads each volume's create_directories, and never lets a plan replace a volume for another one" do
      json = plan_with.instance_variable_get(:@plan)
      disk = ->(name, makes) { { "address" => "vsphere_virtual_disk.web_#{name}", "mode" => "managed", "type" => "vsphere_virtual_disk", "expressions" => { "size" => { "constant_value" => 5 }, "vmdk_path" => { "constant_value" => "volumes/web/#{name}.vmdk" }, "create_directories" => { "constant_value" => makes } } } }
      json["configuration"] = { "root_module" => { "module_calls" => {}, "resources" => [ disk.("data", true), disk.("new", false) ] } }
      json["planned_values"] = { "root_module" => { "resources" => [ file("data", 5), file("new", 5) ] } }
      expect(described_class.new(json).volumes.to_h { [ _1.path, _1.create_directories ] }).to include("volumes/web/data.vmdk" => true, "volumes/web/new.vmdk" => false)
      made = ->(name, **values) { disk_change(name, %w[create], nil, file(name, 5)["values"].merge("datastore" => "datastore1", **values.transform_keys(&:to_s))) }
      expect(plan_with(changes: [ made.("a", create_directories: true), made.("b", create_directories: false), made.("c"), grow(1, 2) ]).new_volume_files).to eq("volumes/web/a.vmdk" => true, "volumes/web/b.vmdk" => false, "volumes/web/c.vmdk" => false)
      # A disk written by hand: Terraform's own to make a folder for, or not.
      elsewhere = [ "db-1/x.vmdk", "volumes/../db-1/x.vmdk", "x.vmdk", "/volumes/web/x.vmdk", "[datastore2] volumes/web/x.vmdk", "volumes/web/x/y.vmdk" ].map { |path| made.("x", vmdk_path: path) }
      expect(plan_with(changes: [ *elsewhere, made.("y", datastore: "datastore2"), made.("z", datastore: nil) ]).new_volume_files).to be_empty
      [ %w[delete create], %w[create delete] ].product([ true, false ]).each do |actions, was|
        values = file("data", 5)["values"].merge("create_directories" => was)
        plan = plan_with(changes: [ disk_change("data", actions, values, values.merge("create_directories" => !was)) ])
        expect(plan.disk_refusals).to eq([ "The plan would replace volume volumes/web/data.vmdk, deleting its data: refused." ])
        expect(plan.disk_refusals(rebuilding: "web", deleting: [ "volumes/web/data.vmdk" ], growing: [ "volumes/web/data.vmdk" ])).to include("The plan would replace volume volumes/web/data.vmdk, deleting its data: refused.")
      end
    end

    it "needs the instance off to turn disk.EnableUUID on, and to grow a volume attached to it, but not one attached to none" do
      expect(plan_with(changes: [ vm_change([ system ], [ system ], enable_disk_uuid: [ false, true ]) ]).power_off?).to be(true)
      expect(plan_with(changes: [ vm_change([ system ], [ system ], enable_disk_uuid: [ nil, false ]) ]).power_off?).to be(false)
      attached = plan_with(planned: [ file("data", 12) ], changes: [ grow(10, 12) ])
      expect(attached.power_off?).to be(true)
      expect(attached.growing_attached_volumes.map(&:path)).to eq([ "volumes/web/data.vmdk" ])
      expect(plan_with(disks: [ system ], planned: [ file("data", 12) ], changes: [ grow(10, 12) ]).power_off?).to be(false) # not attached: no lock
      expect(plan_with(changes: [ vm_change([ system ], [ system, volume ]) ]).power_off?).to be(false) # attaching hot-adds
    end

    it "lets a volume be added or attached, and its VM's system disk grow beside it" do
      added = vm_change([ system, volume ], [ system(30), volume, volume("logs", unit: 2, path: "volumes/old-web/logs.vmdk", uuid: nil) ], unknown: [ {}, {}, { "uuid" => true } ])
      created = disk_change("logs", %w[create], nil, file("logs", 5)["values"])
      grown = vm_change([ system, volume(size: 10) ], [ system, volume(size: 12) ]) # vSphere read the grown file: not the VM's change
      expect(plan_with(changes: [ added, created ]).disk_refusals).to eq([])
      expect(plan_with(changes: [ grown, grow(10, 12) ]).disk_refusals).to eq([])
    end

    # With ovf_deploy, Terraform matches the VM's disks by position: an added one takes the uuid of the disk it is put ahead of.
    it "refuses a volume added ahead of a disk the VM has, on a VM with ovf_deploy, and takes one added last" do
      ovf = [ { "local_ovf_path" => "/images/a.ova" } ]
      data = volume(unit: 2)
      ahead = volume("logs", unit: 1, path: "volumes/web/logs.vmdk", uuid: data["uuid"])
      moved = data.merge("uuid" => nil)
      last = volume("logs", unit: 3, path: "volumes/web/logs.vmdk", uuid: nil)
      unknown = { "uuid" => true }
      check = ->(after, unknown, deploy) { plan_with(changes: [ vm_change([ system, data ], after, unknown:, ovf_deploy: [ deploy, deploy ]) ]).disk_refusals }
      expect(check.([ system, ahead, moved ], [ {}, {}, unknown ], ovf)).to eq([
        %(The plan would change web's disks beyond growing disk0 ("volume-logs" would be added ahead of "volume-data", and Terraform would change the wrong disk): refused.)
      ])
      expect(check.([ system, data, last ], [ {}, {}, unknown ], ovf)).to eq([])
      expect(check.([ system(30), data, last ], [ {}, {}, unknown ], ovf)).to eq([])
      expect(check.([ system, data, ahead.merge("uuid" => nil) ], [ {}, {}, unknown ], [])).to eq([]) # the provider puts it last itself
    end

    it "takes a missing or zero size of an attached volume as not known, and still grows it only with its instance off" do
      [ nil, 0 ].each do |size|
        plan = plan_with(disks: [ system, volume(size:) ], planned: [ file("data", 12) ], changes: [ grow(10, 12) ])
        expect(plan.volumes.sole).to have_attributes(real_gb: nil, stale?: false, instance: "web")
        expect(plan.disk_refusals).to eq([])
        on = plan_with(disks: [ system, volume(size:) ], power_state: "on", changes: [ grow(10, 12) ])
        expect(on.disk_refusals.sole).to include("while web isn't powered off")
        expect(on.disk_refusals(growing: [ "volumes/web/data.vmdk" ])).to eq([])
        shrink = plan_with(disks: [ system, volume(size:) ], changes: [ grow(10, 8) ])
        expect(shrink.disk_refusals).to eq([ "The plan would shrink volume volumes/web/data.vmdk from 10 to 8 GB: refused." ])
      end
    end

    it "reads a volume's unit back as its SCSI target: the provider's unit_number skips the controller's target 7" do
      plan = plan_with(disks: [ system, volume(unit: 1), volume("logs", unit: 7, path: "volumes/web/logs.vmdk"), volume("last", unit: 14, path: "volumes/web/last.vmdk") ],
                       files: [ file, file("logs", 5), file("last", 5) ])
      expect(plan.volumes.to_h { [ _1.path, _1.unit_number ] }).to eq("volumes/web/data.vmdk" => 1, "volumes/web/last.vmdk" => 15, "volumes/web/logs.vmdk" => 8)
      expect([ 0, 6, 7, 14, nil ].map { described_class.scsi_target(_1) }).to eq([ 0, 6, 8, 15, nil ])
      same = vm_change([ system, volume("logs", unit: 7, path: "volumes/web/logs.vmdk") ], [ system, volume("logs", unit: 7, path: "volumes/web/logs.vmdk") ])
      expect(plan_with(changes: [ same ]).disk_refusals).to eq([]) # unit 8 stays unit 8
      moved = vm_change([ system, volume("logs", unit: 7, path: "volumes/web/logs.vmdk") ], [ system, volume("logs", unit: 8, path: "volumes/web/logs.vmdk") ])
      expect(plan_with(changes: [ moved ]).disk_refusals.sole).to include(%("volume-logs" would move from unit 8 to 9))
    end

    it "refuses a detach, a relabel, a unit change or another setting of an attached volume, whatever the change" do
      detached = vm_change([ system, volume ], [ system ])
      relabelled = vm_change([ system, volume ], [ system, volume.merge("label" => "Hard disk 2") ])
      moved = vm_change([ system, volume ], [ system, volume(unit: 3) ])
      other = vm_change([ system, volume ], [ system, volume(io_share_count: 0, keep_on_remove: true) ])
      refusals = [ detached, relabelled, moved, other ].map { plan_with(changes: [ _1 ]).disk_refusals }
      expect(refusals).to eq([
        [ %(The plan would change web's disks beyond growing disk0 ("volume-data" (volumes/web/data.vmdk) would be detached): refused.) ],
        [ %(The plan would change web's disks beyond growing disk0 ("volume-data" relabelled "Hard disk 2"): refused.) ],
        [ %(The plan would change web's disks beyond growing disk0 ("volume-data" would move from unit 1 to 3): refused.) ],
        [ %(The plan would change web's disks beyond growing disk0 ("volume-data"'s io_share_count and keep_on_remove would change): refused.) ]
      ])
      deleting = [ "[datastore1] volumes/web/data.vmdk" ]
      expect(plan_with(changes: [ detached ]).disk_refusals(deleting:)).to eq(refusals.first)
    end

    # Terraform destroys the file first and updates the VM second, whatever the VM's plan looks like.
    it "refuses deleting a volume's file while any VM has it, however the plan takes it off, and takes it once none does" do
      deleting = [ "[datastore1] volumes/web/data.vmdk" ]
      gone = disk_change("data", %w[delete], file["values"], nil)
      words = "The plan would delete volume volumes/web/data.vmdk while it is attached to web: refused."
      relabelled = vm_change([ system, volume ], [ system, volume.merge("label" => "<remove, keep disk>") ])
      [ [ gone ], [ gone, vm_change([ system, volume ], [ system ]) ], [ gone, relabelled ], [ gone, vm_change([ system, volume ], [ system, volume ], num_cpus: [ 1, 2 ]) ] ].each do |changes|
        expect(plan_with(changes:).disk_refusals(deleting:)).to include(words)
      end
      orphan = volume.merge("label" => "orphaned_disk_0", "attach" => false)
      expect(plan_with(disks: [ system, orphan ], changes: [ gone ]).disk_refusals(deleting:)).to eq([ words ])
      other = vm_change([ system, volume ], [ system ]).merge("module_address" => "module.db", "address" => "module.db.vsphere_virtual_machine.this")
      expect(plan_with(changes: [ gone, other ]).disk_refusals(deleting:)).to include("The plan would delete volume volumes/web/data.vmdk while it is attached to db and web: refused.")
      expect(plan_with(disks: [ system ], changes: [ gone ]).disk_refusals(deleting:)).to eq([])
      expect(plan_with(disks: [ system ], changes: [ gone ]).disk_refusals(deleting: [ "volumes/web/other.vmdk" ])).to eq([ "The plan would delete volume volumes/web/data.vmdk, which this change doesn't ask for: refused." ])
    end

    it "finds an instance that has the file wherever it is declared, however its path is written" do
      gone = disk_change("data", %w[delete], file["values"], nil)
      vm = ->(address, disk) { { "address" => address, "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => { "disk" => [ system, disk ] } } }
      doubled = volume.merge("path" => "[datastore1] volumes//web/data.vmdk")
      nested = { "address" => "module.a", "child_modules" => [ { "address" => "module.a.module.b", "resources" => [ vm.("module.a.module.b.vsphere_virtual_machine.this", doubled) ] } ] }
      second = { "address" => "module.c", "resources" => [ vm.("module.c.vsphere_virtual_machine.one", system), vm.("module.c.vsphere_virtual_machine.two", volume) ] }
      refusals = lambda do |root|
        described_class.new({ "prior_state" => { "values" => { "root_module" => root } }, "resource_changes" => [ gone ] }).disk_refusals(deleting: [ "/volumes/web//data.vmdk" ])
      end
      words = ->(on) { [ "The plan would delete volume volumes/web/data.vmdk while it is attached to #{on}: refused." ] }
      expect(refusals.({ "resources" => [ vm.("vsphere_virtual_machine.direct", volume) ] })).to eq(words.("vsphere_virtual_machine.direct"))
      expect(refusals.({ "child_modules" => [ nested ] })).to eq(words.("module.a.module.b.vsphere_virtual_machine.this"))
      expect(refusals.({ "child_modules" => [ second ] })).to eq(words.("c"))
      expect(refusals.({ "resources" => [ vm.("vsphere_virtual_machine.direct", system) ] })).to eq([])
    end

    it "refuses a volume's file replaced, deleted unasked, shrunk or changed otherwise" do
      values = file["values"]
      cases = {
        disk_change("data", %w[delete create], values, values.merge("type" => "eagerZeroedThick")) => "The plan would replace volume volumes/web/data.vmdk, deleting its data: refused.",
        disk_change("data", %w[create delete], values, values) => "The plan would replace volume volumes/web/data.vmdk, deleting its data: refused.",
        disk_change("data", %w[delete], values, nil) => "The plan would delete volume volumes/web/data.vmdk, which this change doesn't ask for: refused.",
        grow(10, 8) => "The plan would shrink volume volumes/web/data.vmdk from 10 to 8 GB: refused.",
        disk_change("data", %w[update], values, values.merge("size" => nil), unknown: { "size" => true }) => "The plan would change volume volumes/web/data.vmdk, but its new size isn't known before the apply: refused.",
        disk_change("data", %w[update], values, values.merge("create_directories" => false)) => "The plan would change volume volumes/web/data.vmdk's create_directories: refused."
      }
      cases.each { |change, words| expect(plan_with(changes: [ change ]).disk_refusals).to eq([ words ]), words }
      computed = disk_change("data", %w[update], values, values.merge("size" => 12, "id" => nil), unknown: { "id" => true })
      expect(plan_with(disks: [ system ], changes: [ computed, disk_change("spare", %w[forget], values, nil) ]).disk_refusals).to eq([])
      expect(plan_with(disks: [ system ], changes: [ disk_change("data", %w[delete], values, nil) ]).disk_refusals(deleting: [ "volumes/web/data.vmdk" ])).to eq([])
    end

    it "refuses a grow of a volume attached to an instance that isn't powered off, until the worker powers it off for one" do
      %w[on suspended].each do |state|
        expect(plan_with(power_state: state, changes: [ grow(10, 12) ]).disk_refusals).to eq([
          "The plan would grow volume volumes/web/data.vmdk while web isn't powered off: ESXi locks the disk of a running instance, and only the volume's own Grow powers it off for one. Refused."
        ])
      end
      expect(plan_with(power_state: "off", changes: [ grow(10, 12) ]).disk_refusals).to eq([])
      expect(plan_with(disks: [ system ], power_state: "on", changes: [ grow(10, 12) ]).disk_refusals).to eq([]) # unattached: no lock
      # The volume's own Grow: the worker powers the instance off for the apply (Runs::VolumeSequence).
      expect(plan_with(power_state: "on", changes: [ grow(10, 12) ]).disk_refusals(growing: [ "[datastore1] volumes/web/data.vmdk" ])).to eq([])
      expect(plan_with(power_state: "on", changes: [ grow(10, 12) ]).disk_refusals(growing: [ "volumes/web/other.vmdk" ]).size).to eq(1)
    end

    it "gives vSphere's size beside state's when it refuses a shrink of a volume whose state is stale" do
      expect(plan_with(disks: [ system, volume(size: 9) ], changes: [ grow(10, 8) ]).disk_refusals).to eq([ "The plan would shrink volume volumes/web/data.vmdk from 10 to 8 GB (vSphere has it at 9 GB): refused." ])
    end

    it "refuses a volume's file created again where refresh found it deleted outside Terraform, or where state still holds it" do
      values = file["values"]
      created = disk_change("data", %w[create], nil, values)
      drift = [ { "address" => "vsphere_virtual_disk.web_data", "change" => { "actions" => %w[delete] } }, { "address" => "vsphere_virtual_disk.web_other", "change" => { "actions" => %w[update] } } ]
      words = [ "The plan would create volume volumes/web/data.vmdk again, but it was deleted or moved outside Terraform: a new empty disk would take its place. Refused." ]
      expect(plan_with(disks: [ system ], files: [], changes: [ created ], drift:).disk_refusals).to eq(words)
      expect(plan_with(disks: [ system ], changes: [ created ]).disk_refusals).to eq(words)
      expect(plan_with(disks: [ system ], files: [], changes: [ created ], drift: drift.drop(1)).disk_refusals).to eq([])
    end

    it "checks a grow against the size vSphere has, never state's alone (spike quirk 1)" do
      # State records 9 GB from a grow that failed on the lock; the file is 8 GB.
      failed_before = plan_with(disks: [ system, volume(size: 8) ], files: [ file("data", 9) ], planned: [ file("data", 12) ], changes: [ grow(9, 12) ])
      expect(failed_before.disk_refusals).to eq([])
      # Grown outside Terraform to 15 GB: a grow to 12 GB would be an extend that shrinks.
      grown_outside = plan_with(disks: [ system, volume(size: 15) ], changes: [ grow(10, 12) ])
      expect(grown_outside.disk_refusals).to eq([ "The plan would grow volume volumes/web/data.vmdk to 12 GB, but vSphere has it at 15 GB already (Terraform's state records 10 GB): grow it beyond 15 GB. Refused." ])
      expect(plan_with(disks: [ system, volume(size: 15) ], changes: [ grow(10, 16) ]).disk_refusals).to eq([])
      expect(plan_with(disks: [ system ], changes: [ grow(10, 12) ]).disk_refusals).to eq([]) # unattached: the worker reads its size
    end

    it "reads a generated file's volumes back from the plan's configuration, and none it can't read as the console wrote them" do
      literal = ->(value) { { "constant_value" => value } }
      call = { "source" => "../../modules/vm",
               "expressions" => { "name" => literal.("web"), "num_cpus" => literal.(1), "memory" => literal.(2048), "disk_gb" => literal.(20), "guest_id" => literal.("debian11_64Guest"),
                                  "dns_zone" => literal.("example.net"), "disk_label" => literal.("disk0"), "enable_disk_uuid" => literal.(true),
                                  "network_id" => { "references" => [ "module.placement.tenant_network_id", "module.placement" ] },
                                  "volume_units" => literal.({ "uploads" => 1, "data" => 2 }),
                                  "volume_paths" => { "references" => %w[vsphere_virtual_disk.web_data.vmdk_path vsphere_virtual_disk.web_data vsphere_virtual_disk.old-web_uploads.vmdk_path vsphere_virtual_disk.old-web_uploads] } } }
      resource = ->(address, path, size) { { "address" => address, "mode" => "managed", "type" => "vsphere_virtual_disk", "expressions" => { "vmdk_path" => literal.(path), "size" => literal.(size) } } }
      resources = [ resource.("vsphere_virtual_disk.web_data", "volumes/web/data.vmdk", 10), resource.("vsphere_virtual_disk.old-web_uploads", "volumes/old-web/uploads.vmdk", 5),
                    resource.("vsphere_virtual_disk.other_data", "volumes/other/data.vmdk", 7), { "address" => "terraform_data.x", "mode" => "managed", "type" => "terraform_data" } ]
      json = { "configuration" => { "root_module" => { "module_calls" => { "web" => call }, "resources" => resources } } }
      declared = -> { described_class.new(json).instances.sole.declared }
      expect(declared.()).to include("disk_uuid" => true, "volumes" => [
        { "name" => "uploads", "size_gb" => 5, "unit" => 1, "path" => "volumes/old-web/uploads.vmdk" }, { "name" => "data", "size_gb" => 10, "unit" => 2, "path" => "volumes/web/data.vmdk" }
      ])
      call["expressions"]["volume_paths"]["references"] = %w[vsphere_virtual_disk.web_data]
      expect(declared.()).to be_nil # a volume whose file it doesn't reference
      call["expressions"]["volume_units"] = { "references" => [ "local.units" ] }
      expect(declared.()).to be_nil # units that aren't literals
      call["expressions"]["volume_units"] = literal.({})
      expect(declared.()).not_to include("volumes")
      call["expressions"].except!("volume_units", "volume_paths", "enable_disk_uuid")
      expect(declared.().keys).not_to include("volumes", "disk_uuid")
    end
  end

  describe "a rebuild (VOLUME-REBUILD)" do
    def system(size = 20) = { "label" => "disk0", "size" => size, "unit_number" => 0, "attach" => false }
    def volume(name = "data", unit: 1, path: "volumes/web/#{name}.vmdk") = { "label" => "volume-#{name}", "size" => 10, "unit_number" => unit, "attach" => true, "path" => path }

    # The old VM's MAC address, which ESXi generated, and the static one the rebuild's file sets (owner, 2026-12-21).
    let(:mac) { "00:0c:29:aa:bb:cc" }
    let(:assigned) { "00:50:56:00:00:07" }

    def card(address = mac, static: false) = [ { "network_id" => "net", "mac_address" => address, "use_static_mac" => static } ]

    def replace(before, after, name: "web", card_after: card(assigned, static: true))
      { "address" => "module.#{name}.vsphere_virtual_machine.this", "module_address" => "module.#{name}", "mode" => "managed", "type" => "vsphere_virtual_machine",
        "change" => { "actions" => %w[delete create], "before" => { "id" => "old-uuid", "disk" => before, "network_interface" => card },
                      "after" => { "disk" => after, "network_interface" => card_after }, "after_unknown" => { "disk" => after.map { { "uuid" => true } } } } }
    end

    def refusals(*changes, rebuilding: "web", rebuilt_from: nil, rebuild_mac: assigned)
      described_class.new({ "resource_changes" => changes }).disk_refusals(rebuilding:, rebuilt_from:, rebuild_mac:)
    end

    it "lets a rebuild replace its own VM with the same disks, and refuses any other replace" do
      disks = [ system, volume, volume("logs", unit: 8, path: "volumes/old-web/logs.vmdk") ]
      expect(refusals(replace(disks, disks))).to eq([])
      expect(refusals(replace(disks, [ system(30), *disks.drop(1) ]))).to eq([]) # a larger system disk: the file's size, made again from the image
      expect(refusals(replace(disks, disks), rebuilding: nil)).to eq([ "The plan would replace web, deleting its disks: refused." ])
      expect(refusals(replace(disks, disks, name: "db"))).to eq([ "The plan would replace db, deleting its disks: refused." ])
    end

    it "refuses a rebuild whose new VM doesn't attach every volume again at its unit, from its file" do
      disks = [ system, volume, volume("logs", unit: 2) ]
      {
        [ system, volume ] => "volumes/web/logs.vmdk would be left off",
        [ *disks, volume("new", unit: 3) ] => "volumes/web/new.vmdk would be attached",
        [ system, volume, volume("logs", unit: 3) ] => %("volume-logs" would move from unit 2 to 3),
        [ system, volume, volume("logs", unit: 2).merge("label" => "volume-other") ] => %("volume-logs" (volumes/web/logs.vmdk) relabelled "volume-other"),
        [ system, volume, volume("logs", unit: 2, path: "volumes/web/other.vmdk") ] => "volumes/web/logs.vmdk would be left off",
        [ system(10), *disks.drop(1) ] => %("disk0" shrunk from 20 to 10 GB),
        [ system.merge("label" => "Hard disk 1"), *disks.drop(1) ] => %("disk0" relabelled "Hard disk 1"),
        [ system.merge("size" => nil), *disks.drop(1) ] => %("disk0"'s new size isn't known before the apply),
        disks.drop(1) => "1 system disk before, 0 after"
      }.each do |after, why|
        expect(refusals(replace(disks, after))).to eq([ "The plan would rebuild web with other disks (#{why}): refused." ]), why
      end
    end

    it "refuses a rebuild whose new VM hasn't the static MAC address its file sets, in ESXi's range (owner, 2026-12-21)" do
      disks = [ system, volume ]
      {
        card(assigned) => "its MAC address wouldn't be static",
        card(nil, static: true) => "#{assigned} would be one not known before the apply",
        card(mac, static: true) => "#{assigned} would be #{mac}",
        card("00:50:56:00:00:09", static: true) => "#{assigned} would be 00:50:56:00:00:09"
      }.each do |after, why|
        expect(refusals(replace(disks, disks, card_after: after)).first).to eq("The plan would rebuild web without the static MAC address its file sets (#{why}): refused."), why
      end
      expect(refusals(replace(disks, disks), rebuild_mac: nil)).to eq([ "The plan would rebuild web without the static MAC address its file sets (the rebuild's file sets none): refused." ])
      # The old VM's ESXi-generated address, kept static, would never power on.
      expect(refusals(replace(disks, disks, card_after: card(mac, static: true)), rebuild_mac: mac)).to eq(
        [ "The plan would rebuild web without the static MAC address its file sets (#{mac} isn't in ESXi's static range): refused.",
          "The plan would give web the static MAC address #{mac}, outside ESXi's static range (00:50:56:00:00:00 to 00:50:56:3f:ff:ff), so it wouldn't power on: refused." ]
      )
    end

    it "refuses any VM given a static MAC address outside ESXi's static range, whatever the change (owner, 2026-12-21)" do
      vm = ->(actions, cards) { { "address" => "module.db.vsphere_virtual_machine.this", "module_address" => "module.db", "mode" => "managed", "type" => "vsphere_virtual_machine",
                                  "change" => { "actions" => actions, "before" => nil, "after" => { "disk" => [], "network_interface" => cards } } } }
      check = ->(change) { described_class.new({ "resource_changes" => [ change ] }).disk_refusals }
      expect(check.(vm.(%w[create], card(mac, static: true)))).to eq([ "The plan would give db the static MAC address #{mac}, outside ESXi's static range (00:50:56:00:00:00 to 00:50:56:3f:ff:ff), so it wouldn't power on: refused." ])
      expect(check.(vm.(%w[create], card("00:50:56:40:00:00", static: true))).sole).to include("00:50:56:40:00:00")
      expect(check.(vm.(%w[create], card(assigned, static: true)))).to eq([])
      expect(check.(vm.(%w[create], card("00:50:56:3f:ff:ff", static: true)))).to eq([])
      expect(check.(vm.(%w[create], card(mac)))).to eq([]) # ESXi's own, not static: every instance never given one
      expect(check.(vm.(%w[create], card(nil, static: true)))).to eq([]) # not known before the apply
      expect(check.(vm.(%w[create], [ *card(assigned, static: true), *card(mac, static: true) ])).sole).to include(mac)
      expect(check.(vm.(%w[delete], nil).tap { _1["change"]["after"] = nil })).to eq([])
    end

    it "checks the create that finishes a rebuild against the VM it recorded and the MAC address its file sets" do
      disks = [ system, volume ]
      create = ->(after, card_after = card(assigned, static: true)) { replace(disks, after, card_after:).tap { _1["change"].merge!("actions" => %w[create], "before" => nil) } }
      recorded = described_class.rebuild_identity(replace(disks, disks))
      expect(recorded).to eq("id" => "old-uuid", "mac_address" => mac, "disks" => disks)
      expect(refusals(create.(disks), rebuilt_from: recorded)).to eq([])
      expect(refusals(create.([ system ]), rebuilt_from: recorded)).to eq([ "The plan would rebuild web with other disks (volumes/web/data.vmdk would be left off): refused." ])
      expect(refusals(create.(disks, card), rebuilt_from: recorded).sole).to include("(its MAC address wouldn't be static)")
      # Any other create is a request's, which no rebuild checks.
      expect(refusals(create.([ system ]))).to eq([])
      expect(refusals(create.([ system ]), rebuilding: "db", rebuilt_from: recorded)).to eq([])
    end

    it "still refuses a rebuild's plan that deletes or replaces a volume's file" do
      values = { "vmdk_path" => "volumes/web/data.vmdk", "size" => 10, "type" => "thin" }
      file = ->(actions) { { "address" => "vsphere_virtual_disk.web_data", "mode" => "managed", "type" => "vsphere_virtual_disk", "change" => { "actions" => actions, "before" => values, "after" => (values unless actions == %w[delete]) } } }
      disks = [ system, volume ]
      expect(refusals(replace(disks, disks), file.(%w[delete create]))).to eq([ "The plan would replace volume volumes/web/data.vmdk, deleting its data: refused." ])
      expect(refusals(replace(disks, disks), file.(%w[delete]))).to eq([ "The plan would delete volume volumes/web/data.vmdk, which this change doesn't ask for: refused." ])
    end

    # A create never triggers a replace, whatever the marker holds (review of #359): no check counts it.
    it "takes any creation of the marker for nothing, and reads a rebuilt file's marker and MAC address back" do
      marker = ->(input, actions: %w[create], unknown: false) { { "address" => "module.a.terraform_data.rebuild", "module_address" => "module.a", "mode" => "managed", "type" => "terraform_data", "name" => "rebuild", "change" => { "actions" => actions, "after" => { "input" => input }, "after_unknown" => { "input" => unknown } } } }
      calls = { "configuration" => { "root_module" => { "module_calls" => { "a" => { "source" => "../../modules/vm" } } } } }
      action = ->(*changes) { described_class.new(calls.merge("resource_changes" => changes)).instances.sole.planned_action }
      expect(action.(marker.(nil))).to eq("no-op") # every VM's, when modules/vm took the marker: nothing in vSphere
      expect(action.(marker.("42"))).to eq("no-op") # a move's target, or a revert's source
      expect(action.(marker.(nil, unknown: true))).to eq("no-op")
      expect(action.(marker.("42", actions: %w[update]))).to eq("update")
      plan = described_class.new(calls.merge("resource_changes" => [ marker.("42") ]))
      expect([ plan.managed_changes, plan.resource_actions, plan.marker_created?("module.a"), plan.marker_created?("module.b") ]).to eq([ [], {}, true, false ])

      literal = ->(value) { { "constant_value" => value } }
      call = { "source" => "../../modules/vm",
               "expressions" => { "name" => literal.("a"), "num_cpus" => literal.(1), "memory" => literal.(2048), "disk_gb" => literal.(20), "guest_id" => literal.("debian11_64Guest"),
                                  "dns_zone" => literal.("example.net"), "disk_label" => literal.("disk0"), "ovf_path" => literal.("/rails/storage/images/x.ova"), "rebuild" => literal.("42"),
                                  "mac_address" => literal.(assigned), "network_id" => { "references" => [ "module.placement.tenant_network_id" ] } } }
      declared = -> { described_class.new({ "configuration" => { "root_module" => { "module_calls" => { "a" => call } } } }).instances.sole.declared }
      expect(declared.()).to include("rebuild" => "42", "image_ovf" => "/rails/storage/images/x.ova", "mac_address" => assigned)
      call["expressions"]["rebuild"] = { "references" => [ "var.x" ] }
      call["expressions"]["mac_address"] = { "references" => [ "var.x" ] }
      expect(declared.().keys).not_to include("rebuild", "mac_address")
    end

    it "reads the marker and the VM's id from the state the plan started from" do
      child = { "address" => "module.web", "resources" => [ { "mode" => "managed", "type" => "terraform_data", "name" => "rebuild", "values" => { "input" => "42" } },
                                                            { "mode" => "managed", "type" => "vsphere_virtual_machine", "name" => "this", "values" => { "id" => "new-uuid" } } ] }
      plan = described_class.new({ "prior_state" => { "values" => { "root_module" => { "child_modules" => [ child ] } } } })
      expect([ plan.marker_in_state("module.web"), plan.state_vm_id("module.web"), plan.marker_in_state("module.db"), plan.vm_change("module.web") ]).to eq([ "42", "new-uuid", nil, nil ])
      bare = { "address" => "module.db", "resources" => [ { "mode" => "managed", "type" => "vsphere_virtual_machine", "name" => "this", "values" => {} } ] }
      expect(described_class.new({ "prior_state" => { "values" => { "root_module" => { "child_modules" => [ bare ] } } } }).marker_in_state("module.db")).to be_nil
    end
  end

  # What an approval also rests on once main has moved (FR-S.2; owner, 2026-12-26).
  describe "#exact_fingerprint" do
    let(:base) do
      { "terraform_version" => "1.17.3", "variables" => { "vsphere_server" => { "value" => "esxi.lan" }, "tenants" => { "value" => {} } },
        "resource_changes" => [
          { "address" => "a.kept", "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => [ "no-op" ], "before" => { "name" => "x" }, "after" => { "name" => "x" } } },
          { "address" => "a.gone", "mode" => "managed", "type" => "vsphere_virtual_machine", "change" => { "actions" => [ "delete" ], "before" => { "id" => "uuid-1", "default_ip_address" => "192.0.2.1" }, "after" => nil } },
          { "address" => "data.a.read", "mode" => "data", "type" => "cloudflare_zone", "change" => { "actions" => [ "read" ], "before" => nil, "after" => { "name" => "example.net" }, "after_unknown" => { "id" => true } } }
        ],
        "output_changes" => { "ip" => { "actions" => [ "create" ], "after" => nil, "after_unknown" => true } } }
    end

    def with(&change) = described_class.new(base.deep_dup.tap(&change))

    def resource(json, address) = json["resource_changes"].find { _1["address"] == address }

    it "differs for what an apply acts on and the fingerprint leaves out" do
      same = described_class.new(base)
      {
        "what is imported" => ->(json) { resource(json, "a.kept")["change"]["importing"] = { "id" => "1" } },
        "a record that moves" => ->(json) { resource(json, "a.kept")["previous_address"] = "a.old" },
        "which thing is deleted" => ->(json) { resource(json, "a.gone")["change"]["before"]["id"] = "uuid-2" },
        "which provider" => ->(json) { resource(json, "a.gone")["provider_name"] = "example.net/other/vsphere" },
        "what is read as it applies" => ->(json) { resource(json, "data.a.read")["change"]["after"]["name"] = "example.com" },
        "what is unknown of an output" => ->(json) { json["output_changes"]["ip"]["after_unknown"] = false },
        "a credential" => ->(json) { json["variables"]["cloudflare_api_token"] = { "value" => "another" } },
        "an allow list" => ->(json) { json["variables"]["access_allow_lists"] = { "value" => { "family" => [ "jane@example.com" ] } } },
        "where it goes" => ->(json) { json["variables"]["vsphere_server"]["value"] = "other.lan" },
        "Terraform itself" => ->(json) { json["terraform_version"] = "1.18.0" }
      }.each do |what, change|
        other = with(&change)
        expect(other.fingerprint).to eq(same.fingerprint), what
        expect(other.exact_fingerprint).not_to eq(same.exact_fingerprint), what
      end
      imported = ->(id) { with { |json| resource(json, "a.kept")["change"]["importing"] = { "id" => id } }.exact_fingerprint }
      expect(imported.call("1")).not_to eq(imported.call("2"))
      expect(with { |json| resource(json, "a.gone")["change"]["actions"] = [ "forget" ] }.exact_fingerprint).not_to eq(same.exact_fingerprint)
    end

    it "is the same whatever moves by itself, or is another tenant's" do
      same = described_class.new(base).exact_fingerprint
      expect(with { |json| resource(json, "a.gone")["change"]["before"]["default_ip_address"] = "192.0.2.9" }.exact_fingerprint).to eq(same)
      expect(with { |json| resource(json, "a.kept")["change"].each_value { |value| value["ttl"] = 1 if value.is_a?(Hash) } }.exact_fingerprint).to eq(same)
      expect(with { |json| json["resource_changes"].reverse! }.exact_fingerprint).to eq(same)
      expect(with { |json| json["variables"]["tenants"]["value"] = { "web" => {} } }.exact_fingerprint).to eq(same) # compared in git (Runs::MainMoved)
    end

    it "is none for a plan that isn't whole or has a part that isn't read, so for several roots when one's is" do
      [ { "errored" => true }, { "complete" => false }, { "deferred_changes" => [ {} ] } ].each { |more| expect(described_class.new(base.merge(more)).exact_fingerprint).to be_nil }
      whole, part = described_class.new(base), described_class.new(base.merge("complete" => false))
      combined = ->(**plans) { Runs::CombinedPlan.new(plans).exact_fingerprint }
      expect(combined.call(shop: whole, network: part)).to be_nil
      expect(combined.call(shop: whole, network: whole)).to eq(combined.call(shop: whole, network: whole)).and(satisfy { _1 != combined.call(network: whole, shop: whole) })
    end
  end
end
