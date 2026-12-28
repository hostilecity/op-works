require "rails_helper"

# What the approvals of rails say (RAILS-CREATE, ADR 0026; mockups rails-create-approve.html, rails-expose-approve.html): every
# setting of the plan in a row, or listed.
RSpec.describe Runs::ChangeSummary do
  let(:operator) { create(:operator) }
  let!(:shop) { railed_tenant!("shop", "public", "protected", "private", interfaces: { "public" => "opt31", "protected" => "opt32", "private" => "opt33" }) }
  let(:web) { on_rail!(shop, "web-1", "protected") }
  let(:file) { Generated::TenantAccessFile }

  def planned(address, *actions, value) = { "address" => address, "mode" => "managed", "type" => address[/(opnsense_[a-z_]+|vsphere_host_port_group)/, 1], "change" => { "actions" => actions, "before" => (value unless actions == [ "create" ]), "after" => (value if actions == [ "create" ]), "after_unknown" => (actions == [ "create" ] ? { "id" => true } : {}) } }

  def held(changes, side) = { "root_module" => { "resources" => changes.filter_map { |change| (values = change["change"][side] || (change["change"]["before"] if change["change"]["actions"] == [ "no-op" ])) && change.slice("address", "mode", "type").merge("values" => values) } } }

  def plan(*changes, **rest) = Runs::TerraformPlan.new({ "resource_changes" => changes, "prior_state" => { "values" => held(changes, "before") }, "planned_values" => held(changes, "after"), "variables" => { "tenants" => { "value" => Generated::TenantsFile.of(shop.all_rails).entries.to_h { [ _1[:key], _1.stringify_keys ] } }, "wan_interface" => { "value" => "wan" } }, **rest.stringify_keys })

  def rows(facts) = facts["rows"].map { [ _1["label"], _1["was"], _1["value"], _1["note"], *_1["lines"] ].compact }

  def net(rail) = planned(%(module.tenant["#{rail.key}"].opnsense_firewall_alias.net[0]), "no-op", { "name" => rail.alias_name, "type" => "network", "content" => [ rail.cidr ] })

  def rule(from:, on:, to:, port:, protocol: "TCP") = { "sequence" => 5000, "enabled" => true, "description" => "opw", "interface" => { "interface" => [ on ], "invert" => false }, "filter" => { "quick" => true, "action" => "pass", "direction" => "in", "protocol" => protocol, "source" => { "net" => from, "port" => "", "invert" => false }, "destination" => { "net" => to, "port" => port, "invert" => false } } }

  def alias_of(name, type, *content) = { "name" => name, "type" => type, "content" => content, "enabled" => true, "description" => "opw" }

  describe "a port exposed" do
    let(:change) { ExposeRequest.new(instance: web, operation: "expose", params: { "name" => "https", "ports" => "443", "protocol" => "TCP" }).submit!(actor: operator) }
    let(:own) { "module.access_tenant_shop" }
    let(:id) { change.exposure["opens"].sole["id"] }

    def made(*actions, on: "opt31", from: shop.all_rails.first.alias_name, content: "web-1.example.net")
      [ net(shop.all_rails.first), planned(%(#{own}.opnsense_firewall_filter.openings["#{id}"]), *actions, rule(from:, on:, to: file.host_alias("web-1"), port: file.port_alias("web-1", "https"))),
        planned(%(#{own}.opnsense_firewall_alias.hosts["web-1"]), *actions, alias_of(file.host_alias("web-1"), "host", content)), planned(%(#{own}.opnsense_firewall_alias.ports["web-1/https"]), *actions, alias_of(file.port_alias("web-1", "https"), "port", "443")) ]
    end

    it "says the port and who can reach it, and nothing else changes" do
      facts = described_class.new(change, plan(*made("create"))).to_h
      expect(rows(facts)).to eq([ [ "Port", "TCP 443", "https, on web-1" ], [ "Can reach it", "shop's public rail", "Every instance on it, on 443" ] ])
      expect(facts).to include("complete" => true, "also" => [])
    end

    it "lists what isn't so: from elsewhere, on another interface, or an alias of something else" do
      expect(described_class.new(change, plan(*made("create", from: "opw_other"))).to_h["complete"]).to be(false)
      expect(described_class.new(change, plan(*made("create", on: "opt32"))).to_h["complete"]).to be(false)
      expect(described_class.new(change, plan(*made("create", content: "db-1.example.net"))).to_h["complete"]).to be(false)
    end

    it "says that it closes, and to whom" do
      change.update_columns(exposure: change.exposure.merge("operation" => "remove"))
      facts = described_class.new(change, plan(*made("delete"))).to_h
      expect(rows(facts)).to eq([ [ "Port", "TCP 443", "Deleted", "https, on web-1" ] ])
      expect(facts["effects"].map { _1["text"] }).to eq([ "Nothing on shop's public rail reaches it any more" ])
      expect(facts["complete"]).to be(true)
    end
  end

  describe "a tenant with rails" do
    def change(step, *files) = ChangeRequest.new(kind: "tenant", root: "network", files: [ { "tenants" => { "tenant" => "shop", "step" => step, "entries" => [] } }, *files ])

    it "says its rails, their networks and that nothing is open yet, with one line for each" do
      made = shop.all_rails.map { |rail| planned(%(module.tenant["#{rail.key}"].opnsense_interfaces_vlan.this), "create", { "tag" => rail.vlan_id, "parent" => "igb1", "description" => "opw #{rail.interface_name}", "priority" => 0 }) }
      groups = shop.all_rails.map { |rail| planned(%(vsphere_host_port_group.tenant["#{rail.key}"]), "create", { "name" => rail.interface_name, "vlan_id" => rail.vlan_id, "virtual_switch_name" => "vSwitch1", "allow_promiscuous" => false, "allow_mac_changes" => false, "allow_forged_transmits" => false }) }
      facts = described_class.new(change("create"), Runs::CombinedPlan.new("host" => plan(*groups), "network" => plan(*made))).to_h
      expect(rows(facts)).to eq([ [ "Rails", "Public, Protected and Private", "13 instances on each" ], [ "Networks", "10.28.192.0/28, 10.27.192.0/28 and 10.29.192.0/28" ],
                                  [ "Between them", "Nothing yet", "Public reaches Protected, and Protected reaches Private, on ports you expose" ],
                                  [ "Port groups", "3", "t_shop_public, VLAN 2801 on vSwitch1", "t_shop_protected, VLAN 2701 on vSwitch1", "t_shop_private, VLAN 2901 on vSwitch1" ],
                                  [ "VLANs", "3", "VLAN 2801, on igb1", "VLAN 2701, on igb1", "VLAN 2901, on igb1" ] ])
      expect(facts["also"]).to eq([])
      expect(facts["rows"].select { _1["technical"] }.pluck("label")).to eq([ "Port groups", "VLANs" ]) # in Technical details
    end

    it "lists each port that a rail opens as it becomes ready" do
      state = file.new(tenant: "shop", state: { "tenant" => "shop", "vms" => { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                                                "openings" => [ { "id" => "o000001", "from" => "shop/public", "vm" => "web-1", "port" => "https" } ] }).state
      own = "module.access_tenant_shop"
      facts = described_class.new(change("assign", { "tenant_access" => { "tenant" => "shop", "state" => state } }),
                                  plan(net(shop.all_rails.first), planned(%(#{own}.opnsense_firewall_filter.openings["o000001"]), "create", rule(from: shop.all_rails.first.alias_name, on: "opt31", to: file.host_alias("web-1"), port: file.port_alias("web-1", "https"))),
                                       planned(%(#{own}.opnsense_firewall_alias.hosts["web-1"]), "create", alias_of(file.host_alias("web-1"), "host", "web-1.example.net")),
                                       planned(%(#{own}.opnsense_firewall_alias.ports["web-1/https"]), "create", alias_of(file.port_alias("web-1", "https"), "port", "443")))).to_h
      expect(rows(facts)).to eq([ [ "Opens", "1", "tenant shop, public (10.28.192.0/28) → web-1 (web-1.example.net), TCP 443" ] ])
      expect(facts["complete"]).to be(true)
    end
  end

  describe "one rail of a tenant that stays (RAILS-ADD-DROP)" do
    let(:rail) { shop.rail_for("private") }

    def change(step, *files, **more) = ChangeRequest.new(kind: "tenant", root: "network", files: [ { "tenants" => { "tenant" => "shop", "step" => step, "rail" => rail.key, **more.stringify_keys, "entries" => [] } }, *files ])

    it "says the one that is added, with its network's own things" do
      vlan = planned(%(module.tenant["#{rail.key}"].opnsense_interfaces_vlan.this), "create", { "tag" => rail.vlan_id, "parent" => "igb3", "description" => "opw", "priority" => 0 })
      group = planned(%(vsphere_host_port_group.tenant["#{rail.key}"]), "create", { "name" => rail.interface_name, "vlan_id" => rail.vlan_id, "virtual_switch_name" => "vSwitch2", "allow_promiscuous" => false, "allow_mac_changes" => false, "allow_forged_transmits" => false })
      facts = described_class.new(change("create"), Runs::CombinedPlan.new("host" => plan(group), "network" => plan(vlan))).to_h
      expect(rows(facts)).to eq([ [ "Rail", "Private", "13 instances" ], [ "Address range", rail.cidr ], [ "Opens", "Nothing yet", "Its rules need a second approval" ], [ "Port group", "t_shop_private", "VLAN 2901 on vSwitch2" ], [ "Network", "VLAN 2901", "On igb3" ] ])
      expect(facts).to include("complete" => true, "also" => [])
    end

    it "says the one that goes, with each rule of its, and nothing of the others" do
      gone = %(module.access_tenant_shop.opnsense_firewall_filter.egress["e000001"])
      egress = planned(gone, "delete", rule(from: rail.alias_name, on: "opt33", to: "Sentry", port: "443"))
      facts = described_class.new(change("drop", { "delete" => file.path_for("shop") }, gone: [ gone ]), plan(net(rail), egress)).to_h
      expect(rows(facts).first).to eq([ "Rail", "Private", "Deleted" ])
      expect(rows(facts).last).to eq([ "Its rules", "1 rule", "tenant shop, private (10.29.192.0/28) → Sentry, TCP 443" ])
      expect(facts).to include("complete" => true, "also" => [])

      other = planned(%(module.tenant["shop/public"].opnsense_firewall_alias.net[0]), "delete", { "name" => "opw_x", "type" => "network", "content" => [ "10.28.192.0/28" ] })
      expect(described_class.new(change("drop"), plan(other)).to_h["complete"]).to be(false)
    end

    it "says that its addresses are free once its network is gone" do
      vlan = planned(%(module.tenant["#{rail.key}"].opnsense_interfaces_vlan.this), "delete", { "tag" => rail.vlan_id, "parent" => "igb3" })
      facts = described_class.new(change("remove"), Runs::CombinedPlan.new("network" => plan(vlan))).to_h
      expect(rows(facts)).to eq([ [ "Rail", "Private", "Deleted" ] ])
      expect(facts["effects"].map { _1["text"] }).to eq([ "Its address range is free again" ])
    end
  end

  it "calls a tenant's only rail by the tenant's name" do
    railed_tenant!("solo", "protected")
    expect([ TenantRail.label("solo/protected"), TenantRail.label("shop/public"), TenantRail.label("old") ]).to eq([ "solo", "shop, public", "old" ])
  end
end
