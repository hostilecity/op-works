require "rails_helper"

# Reading a project's plan for its instances (P1-IMPORT), from `terraform show -json`.
RSpec.describe Runs::TerraformPlan do
  let(:plan) { described_class.parse(file_fixture("plan_fleet.json").read) }

  it "lists each vm module in git or state, with what vSphere reports and what the plan would do" do
    expect(plan.instances.map(&:to_h)).to eq([
      { name: "fleet", address: "module.fleet", in_git: true, in_state: true, planned_action: "no-op", power_state: "on", num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21", dns_name: "fleet-vm.example.net", guest_id: "debian11_64Guest", drift: [], fleet_agent: true, ovf_path: nil, network: nil, declared: nil },
      { name: "newbox", address: "module.newbox", in_git: true, in_state: false, planned_action: "create", power_state: nil, num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: nil, dns_name: nil, guest_id: "otherLinux64Guest", drift: [], fleet_agent: nil, ovf_path: nil, network: nil, declared: nil },
      { name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, planned_action: "update", power_state: "off", num_cpus: 2,
        memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.22", dns_name: "sandbox-vm.example.net", guest_id: "debian11_64Guest", drift: [], fleet_agent: false, ovf_path: nil, network: nil, declared: nil }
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

  it "reads an imported VM's call, from modules/vm/imported, as in git with its agent (#102, R103-5)" do
    json = { "configuration" => { "root_module" => { "module_calls" => {
      "fleet" => { "source" => "../../modules/vm/imported", "expressions" => { "fleet_agent" => { "constant_value" => true } } }
    } } } }
    expect(described_class.new(json).instances.sole).to have_attributes(name: "fleet", in_git: true, fleet_agent: true)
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
