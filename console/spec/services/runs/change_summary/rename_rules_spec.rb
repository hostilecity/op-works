require "rails_helper"

# What a rename's page says of its plans (INSTANCE-RENAME, CHANGE-PAGE), the first and those tried again.
RSpec.describe Runs::ChangeSummary::RenameRules do
  let!(:shop) { new_tenant!("shop", root_written: true) }
  let(:instance) { rename_instance! }

  before { vm_access! }

  def said(change, plan, network: nil)
    facts = Runs::ChangeSummary.for(change, network ? Runs::CombinedPlan.new("shop" => plan, "network" => network) : plan)
    [ facts["rows"].map { _1.values_at("label", "was", "value") }, facts["effects"].map { _1["text"] }, facts["also"].map { _1["address"] }, facts["complete"] ]
  end

  def rows(*wanted) = { name: [ "Name", "web-1", "shop-1" ], dns: [ "DNS name", "web-1-vm.example.net", "shop-1-vm.example.net" ] }.values_at(*wanted)

  it "says the name and the DNS name, and that the old one stops" do
    expect(said(rename_change!(instance), rename_plan)).to eq([ rows(:name, :dns), [ "web-1-vm.example.net stops working right away" ], [], true ])
  end

  it "says what a new DNS name interrupts, each only when there is some" do
    services!("shop", "edge-1", tunnel_services(route("app.example.net", "web-1")))
    change = rename_change!(instance)
    expect(said(change, rename_plan)[1]).to eq([ "web-1-vm.example.net stops working right away", "app.example.net is interrupted briefly" ])
    InstanceService.delete_all
    change.update_columns(state: "rejected")
    rules!
    expect(said(rename_change!(instance), rename_plan, network: rename_rules_plan)).to eq([ rows(:name, :dns), [ "web-1-vm.example.net stops working right away", "Access rules for web-1 are interrupted briefly" ], [], true ])
  end

  it "says that nothing stops when the name changes alone" do
    rules!
    change = rename_change!(instance, dns_label: "web-1-vm")
    expect(said(change, rename_plan(dns: %w[web-1-vm web-1-vm]), network: rename_rules_plan(dns: [ "web-1-vm.example.net" ] * 2))).to eq([ rows(:name), [], [], true ])
  end

  it "says the same names for what is left when it is tried again, with nothing that stopped already" do
    rules!
    change = rename_change!(instance)
    created = planned("module.shop-1.cloudflare_record.this[0]", "create", after: record_of("shop-1-vm"), unknown: { "id" => true, "hostname" => true })
    expect(said(change, rename_plan("shop-1", "shop-1", record: nil, extra: [ created ]), network: rename_rules_plan)).to eq([ rows(:name, :dns), [], [], true ])
    elsewhere = planned("module.shop-1.cloudflare_record.this[0]", "create", after: record("shop-1-vm", content: "192.0.2.99"), unknown: { "id" => true, "hostname" => true })
    expect(said(change, rename_plan("shop-1", "shop-1", record: nil, extra: [ elsewhere ]))[2]).to eq([ "module.shop-1.cloudflare_record.this[0]" ])
    expect(said(change, plan_of, network: rename_rules_plan)).to eq([ rows(:name, :dns), [], [], true ])
  end

  it "lists what isn't the rename's: another instance, another output, a rule's other setting, a record left as it was" do
    rules!
    change = rename_change!(instance)
    other = planned("module.db-1.vsphere_virtual_machine.this", "update", before: old_vm("db-1"), after: old_vm("db-1", memory: 8192))
    expect(said(change, rename_plan(extra: [ other ]), network: rename_rules_plan(filter: { "sequence" => 7 }))[2..]).to eq([ [ "module.db-1.vsphere_virtual_machine.this", 'module.access_tenant_shop.opnsense_firewall_filter.targets["t000001"]' ], false ])
    outputs = { "web-1-ipv4" => { "actions" => %w[delete] }, "shop-1-ipv4" => { "actions" => %w[update] } }
    expect(said(change, rename_plan(outputs:), network: rename_rules_plan)[2]).to eq([ "output shop-1-ipv4" ])
    change.update_columns(state: "rejected")
    only = rename_change!(instance, dns_label: "web-1-vm")
    expect(said(only, rename_plan)[2]).to eq([ "module.shop-1.cloudflare_record.this[0]" ])
  end
end
