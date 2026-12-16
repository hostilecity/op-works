require "rails_helper"

# Reading a project's plan for its instances (P1-IMPORT), from `terraform show -json`.
RSpec.describe Runs::TerraformPlan do
  let(:plan) { described_class.parse(file_fixture("plan_fleet.json").read) }

  it "lists each vm module in git or state, with what vSphere reports and what the plan would do" do
    expect(plan.instances.map(&:to_h)).to eq([
      { name: "fleet", address: "module.fleet", in_git: true, in_state: true, planned_action: "no-op", power_state: "on", num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21", dns_name: "fleet-vm.example.net", guest_id: "debian11_64Guest", drift: [], fleet_agent: true, ovf_path: nil, network: nil, declared: nil,
        disk_label: "disk0", disk_count: 1 },
      { name: "newbox", address: "module.newbox", in_git: true, in_state: false, planned_action: "create", power_state: nil, num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: nil, dns_name: nil, guest_id: "otherLinux64Guest", drift: [], fleet_agent: nil, ovf_path: nil, network: nil, declared: nil,
        disk_label: nil, disk_count: 1 },
      { name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, planned_action: "update", power_state: "off", num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.22", dns_name: "sandbox-vm.example.net", guest_id: "debian11_64Guest", drift: [], fleet_agent: false, ovf_path: nil, network: nil, declared: nil,
        disk_label: "disk0", disk_count: 1 }
    ])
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
    expect(described_class.new(json).instances.sole).to have_attributes(name: "fleet", in_git: true, fleet_agent: true, disk_label: nil, disk_count: nil)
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
    agents = described_class.new(json).instances.to_h { [ _1.name, _1.fleet_agent ] }
    expect(agents).to include("spike-01" => true, "spike-02" => true, "0" => nil)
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
    expect(instances["sandbox"]).to have_attributes(in_git: false, in_state: true, fleet_agent: nil)
    expect(instances["fleet"].ipv4).to be_nil
  end

  it "needs the VM off only when an update changes a VM's vCPU or memory (FR-2.3)" do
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
end
