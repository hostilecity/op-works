require "rails_helper"

# The move check (TENANT-MOVE, ADR 0023 point 5): each of a move's three plans may do only its part of the move.
RSpec.describe Runs::MoveCheck do
  let!(:ci) { new_tenant!("ci", posture: "protected", interface_identifier: "opt9", root_written: true) }
  let(:egress) { [ { "id" => "e000001", "alias" => "github", "ports" => "443", "protocol" => "TCP" }, { "id" => "e000002", "alias" => "smtp", "ports" => "587", "protocol" => "TCP" } ] }
  let(:before) { { "network" => "protected", "host" => "sandbox-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => egress } }
  let(:change) do
    after = before.merge("network" => "tenant", "tenant" => "ci", "egress" => egress.first(1))
    ChangeRequest.new(kind: "move", root: "ci", source_root: "legacy/shadetree", title: "Move sandbox into tenant ci", move_restore: { "source" => {}, "access" => before },
                      target_path: "tf-config/tenants/ci/instance_sandbox.tf",
                      files: [ { "write" => { "name" => "sandbox" } }, { "import" => { "name" => "sandbox", "record_id" => MovePlans::RECORD_ID } },
                               { "access" => { "name" => "sandbox", "state" => after } } ])
  end

  def refusals(key, json, first: true) = described_class.new(change, first:).refusals(key, Runs::TerraformPlan.new(json))

  def refused(key, json, first: true)
    described_class.new(change, first:).check!(key => Runs::TerraformPlan.new(json))
  rescue Runs::Failure => e
    e
  end

  describe "the target's plan" do
    it "allows the two imports with their IDs, the card's move and the record's content and allow_overwrite" do
      expect(refusals("ci", move_target_plan)).to be_empty
      expect(refusals("ci", move_target_plan(card: false))).to be_empty # already on the target's port group (a mapped tenant's VM)
      expect(refusals("ci", move_target_plan(record_after: { "name" => "sandbox-vm", "type" => "A", "ttl" => 3600, "zone_id" => MovePlans::RECORD_ID.split("/").first, "content" => nil, "allow_overwrite" => false }))).to be_empty
    end

    # A move imports the VM and its record only, so the target's plan creates the rebuild marker beside them: a create
    # never replaces anything (VOLUME-REBUILD; review of #359).
    it "takes the rebuild marker's creation for nothing, whatever it holds" do
      [ nil, "42" ].each do |input|
        marker = resource_change("module.sandbox.terraform_data.rebuild", "terraform_data", %w[create], after: { "input" => input })
        expect(refusals("ci", move_target_plan(extra: [ marker ]))).to be_empty
      end
      updated = resource_change("module.sandbox.terraform_data.rebuild", "terraform_data", %w[update], before: { "input" => nil }, after: { "input" => "42" })
      expect(refusals("ci", move_target_plan(extra: [ updated ]))).to eq([ "update module.sandbox.terraform_data.rebuild" ])
    end

    it "lets a resume import what's left, but the first plan must import both" do
      expect(refusals("ci", move_target_plan(imports: [ :record ]), first: false)).to be_empty
      expect(refusals("ci", move_target_plan(imports: []), first: false)).to be_empty
      expect(refusals("ci", move_target_plan(imports: [ :record ]))).to eq([ "leave module.sandbox.vsphere_virtual_machine.this unimported" ])
    end

    it "refuses a replace, a destroy, another address, a second VM, another ID and any other attribute" do
      replace = move_target_plan.tap { _1["resource_changes"][0]["change"]["actions"] = %w[delete create] }
      expect(refused("ci", replace).message).to eq("ci's plan would import, delete, and create module.sandbox.vsphere_virtual_machine.this, which a move never does: nothing was applied")
      destroy = move_target_plan(extra: [ resource_change("module.other.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[delete]) ])
      expect(refusals("ci", destroy)).to eq([ "delete module.other.vsphere_virtual_machine.this" ])
      second = move_target_plan(extra: move_target_plan("db")["resource_changes"])
      expect(refusals("ci", second)).to eq([ "import and update module.db.vsphere_virtual_machine.this", "import and update module.db.cloudflare_record.this[0]" ])
      expect(refusals("ci", move_target_plan(record_id: "#{'1' * 32}/#{'2' * 32}")).first).to start_with("import module.sandbox.cloudflare_record.this[0] as 11111111")
      sized = move_vm_values.except("default_ip_address").merge("num_cpus" => 2, "network_interface" => [ move_vm_values["network_interface"].first.merge("network_id" => "net-ci") ])
      expect(refusals("ci", move_target_plan(vm_after: sized))).to eq([ "change module.sandbox.vsphere_virtual_machine.this's num_cpus" ])
      renamed = { "name" => "other-vm", "type" => "A", "ttl" => 3600, "zone_id" => MovePlans::RECORD_ID.split("/").first, "content" => "10.28.0.22", "allow_overwrite" => false }
      expect(refusals("ci", move_target_plan(record_after: renamed))).to eq([ "change module.sandbox.cloudflare_record.this[0]'s name" ])
      created = move_target_plan.tap { _1["resource_changes"][1]["change"]["actions"] = %w[create] }
      expect(refusals("ci", created)).to eq([ "import and create module.sandbox.cloudflare_record.this[0]" ])
    end
  end

  describe "the source's plan" do
    it "allows only forgetting module.<vm>" do
      expect(refusals("legacy/shadetree", move_source_plan)).to be_empty
      destroy = move_source_plan(extra: [ resource_change("module.sandbox.vsphere_virtual_machine.vm", "vsphere_virtual_machine", %w[delete]) ])
      expect(refusals("legacy/shadetree", destroy)).to eq([ "delete module.sandbox.vsphere_virtual_machine.vm" ])
      other = move_source_plan(extra: [ resource_change("module.web.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[forget]) ])
      expect(refused("legacy/shadetree", other).message).to include("shadetree (Legacy)'s plan would forget module.web.vsphere_virtual_machine.this")
    end

    it "requires the first plan to forget exactly the VM and its record, which a resume's may already have (review of #248, item 2)" do
      expect(refusals("legacy/shadetree", empty_plan)).to eq([ "leave module.sandbox.vsphere_virtual_machine.this unforgotten", "leave module.sandbox.cloudflare_record.this[0] unforgotten" ])
      expect(refusals("legacy/shadetree", empty_plan, first: false)).to be_empty
      only_vm = move_source_plan.tap { _1["resource_changes"].pop }
      expect(refusals("legacy/shadetree", only_vm)).to eq([ "leave module.sandbox.cloudflare_record.this[0] unforgotten" ])
    end
  end

  describe "the network project's plan" do
    it "allows the VM's own egress onto the target's interface, and the deletion of what the target already holds" do
      expect(refusals("network", move_network_plan(dropped: [ "e000002" ]))).to be_empty
      replaced = move_network_plan.tap { _1["resource_changes"][0]["change"]["actions"] = %w[delete create] }
      expect(refusals("network", replaced)).to be_empty
    end

    it "refuses a rule for egress already held, another interface, and anything outside its own rules" do
      held = move_network_plan(moved: %w[e000001 e000002])
      expect(refusals("network", held)).to eq([ "update module.access_sandbox.opnsense_firewall_filter.egress[\"e000002\"]" ])
      expect(refusals("network", move_network_plan(interface: "opt3"))).to eq([ "put module.access_sandbox.opnsense_firewall_filter.egress[\"e000001\"] on opt3, not tenant ci's opt9" ])
      deleted = move_network_plan.tap { _1["resource_changes"][0]["change"]["actions"] = %w[delete] }
      expect(refusals("network", deleted)).to eq([ "delete module.access_sandbox.opnsense_firewall_filter.egress[\"e000001\"]" ])
      extra = [ resource_change('module.tenant["ci"].opnsense_kea_subnet.this', "opnsense_kea_subnet", %w[update]),
                resource_change("module.access_sandbox.opnsense_firewall_alias.host", "opnsense_firewall_alias", %w[update]) ]
      expect(refusals("network", move_network_plan(extra:))).to eq([ "update module.tenant[\"ci\"].opnsense_kea_subnet.this", "update module.access_sandbox.opnsense_firewall_alias.host" ])
    end

    it "refuses a rule whose interface isn't known, or that changes more than its interface and source" do
      unknown = move_network_plan.tap { _1["resource_changes"][0]["change"]["after"] = { "interface" => nil } }
      expect(refusals("network", unknown)).to eq([ "put module.access_sandbox.opnsense_firewall_filter.egress[\"e000001\"] on an interface the plan doesn't show" ])
      moved = move_network_plan.tap do |plan|
        change = plan["resource_changes"][0]["change"]
        change["before"].merge!("description" => "opw sandbox egress e000001 to github", "filter" => { "source" => { "net" => "opw_host_sandbox" }, "action" => "pass" })
        change["after"].merge!("description" => "opw sandbox egress e000001 to github", "filter" => { "source" => { "net" => "opw_t_ci" }, "action" => "pass" })
      end
      expect(refusals("network", moved)).to be_empty
      moved["resource_changes"][0]["change"]["after"]["filter"]["action"] = "block"
      moved["resource_changes"][0]["change"]["after"]["description"] = "other"
      expect(refusals("network", moved)).to eq([ "change module.access_sandbox.opnsense_firewall_filter.egress[\"e000001\"]'s description and filter" ])
      created = move_network_plan.tap { _1["resource_changes"][0]["change"].merge!("actions" => %w[create], "before" => nil) }
      expect(refusals("network", created)).to be_empty
      ci.update!(interface_identifier: nil, state: "awaiting_assignment")
      expect(refusals("network", move_network_plan)).to eq([ "move module.access_sandbox.opnsense_firewall_filter.egress[\"e000001\"] while tenant ci's interface isn't known" ])
    end

    it "allows nothing for a VM without an access file" do
      change.files.pop
      change.move_restore = { "source" => {}, "access" => nil }
      expect(refusals("network", empty_plan)).to be_empty
      expect(refusals("network", move_network_plan)).to eq([ "update module.access_sandbox.opnsense_firewall_filter.egress[\"e000001\"]" ])
    end
  end
end
