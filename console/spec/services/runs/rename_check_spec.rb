require "rails_helper"

# The rename check (INSTANCE-RENAME): whatever a plan does beyond the short list of what a rename does is refused.
RSpec.describe Runs::RenameCheck do
  let(:instance) { rename_instance! }
  let(:change) { rename_change!(instance) }

  before do
    new_tenant!("shop", root_written: true)
    vm_access!
  end

  def refusals(plan, key: "shop", first: true, change: self.change) = described_class.new(change, first:).refusals(key, plan)

  def vm_plan(**after)
    before = old_vm("web-1", volumes: [ Renames::VOLUME ])
    rename_plan(vm: { after: before.merge("name" => "shop-1").merge(after.transform_keys(&:to_s)) })
  end

  describe "the tenant's root" do
    it "allows the VM moved and renamed in place, its record replaced and its output renamed" do
      expect(refusals(rename_plan)).to eq([])
      expect { described_class.new(change, first: true).check!(rename_plan) }.not_to raise_error
    end

    it "allows the DNS name to change alone, and the name alone" do
      dns_only = rename_change!(instance, name: "web-1", dns_label: "store", state: "rejected")
      expect(refusals(rename_plan("web-1", "web-1", dns: %w[web-1-vm store]), change: dns_only)).to eq([])

      other = { "web-1-ipv4" => { "actions" => %w[delete] } }
      expect(refusals(rename_plan("web-1", "web-1", dns: %w[web-1-vm store], outputs: other), change: dns_only)).to eq([ "delete output web-1-ipv4" ])

      name_only = rename_change!(instance, dns_label: "web-1-vm", state: "rejected")
      expect(refusals(rename_plan(dns: %w[web-1-vm web-1-vm]), change: name_only)).to eq([])
      expect(refusals(rename_plan, change: name_only)).to eq([ "delete and create module.shop-1.cloudflare_record.this[0]" ])
    end

    # The rule of the whole spec: no plan of a rename deletes or replaces a VM, a volume or a disk, protected or not, first
    # plan or one tried again.
    [ false, true ].product([ true, false ]).each do |guarded, first|
      context "with #{guarded ? 'a protected' : 'an unprotected'} instance, on #{first ? 'the first plan' : 'a plan tried again'}" do
        before { instance.update!(protected: guarded) }

        {
          "deletes the VM" => [ "module.shop-1.vsphere_virtual_machine.this", %w[delete] ],
          "deletes the VM at its old address" => [ "module.web-1.vsphere_virtual_machine.this", %w[delete] ],
          "replaces the VM" => [ "module.shop-1.vsphere_virtual_machine.this", %w[delete create] ],
          "replaces the VM, the new one first" => [ "module.shop-1.vsphere_virtual_machine.this", %w[create delete] ],
          "creates another VM" => [ "module.shop-1.vsphere_virtual_machine.this", %w[create] ],
          "forgets the VM" => [ "module.web-1.vsphere_virtual_machine.this", %w[forget] ]
        }.each do |what, (address, actions)|
          it "refuses one that #{what}" do
            values = old_vm("web-1", volumes: [ Renames::VOLUME ])
            plan = rename_plan(vm: nil, extra: [ planned(address, actions, before: (values unless actions == %w[create]), after: (values.merge("name" => "shop-1") if actions.include?("create"))) ])
            expect(refusals(plan, first:)).to include("#{actions.join(' and ')} #{address}")
          end
        end

        [ %w[delete], %w[delete create], %w[create delete], %w[create], %w[update], %w[forget] ].each do |actions|
          it "refuses one that would #{actions.join(' and ')} its volume's disk" do
            disk = planned("vsphere_virtual_disk.web-1_data", actions, before: volume_file(Renames::VOLUME, 10), after: volume_file(Renames::VOLUME, actions == %w[update] ? 20 : 10))
            expect(refusals(rename_plan(extra: [ disk ]), first:)).to eq([ "#{actions.join(' and ')} vsphere_virtual_disk.web-1_data" ])
          end
        end

        it "refuses another instance's VM deleted, replaced or changed" do
          [ %w[delete], %w[delete create], %w[update] ].each do |actions|
            other = planned("module.db-1.vsphere_virtual_machine.this", actions, before: old_vm("db-1"), after: old_vm("db-1", cpus: 4))
            expect(refusals(rename_plan(extra: [ other ]), first:)).to eq([ "#{actions.join(' and ')} module.db-1.vsphere_virtual_machine.this" ])
          end
        end

        it "refuses the volume taken off the VM, a disk changed, added or relabelled" do
          before = old_vm("web-1", volumes: [ Renames::VOLUME ])
          system, volume = before["disk"]
          { [ system ] => /disk\[#{Regexp.escape(Renames::VOLUME)}\]/, [ system.merge("size" => 80), volume ] => /disk\[disk0\]\.size/, [ system.merge("label" => "Hard disk 1"), volume ] => /disk\[/,
            [ system, volume, vm_volume("volumes/web-1/more.vmdk", 2) ] => /more\.vmdk/ }.each do |disks, said|
            found = refusals(rename_plan(vm: { after: before.merge("name" => "shop-1", "disk" => disks) }), first:)
            expect(found.sole).to match(/\Achange module\.shop-1\.vsphere_virtual_machine\.this's /).and match(said)
          end
        end
      end
    end

    it "refuses any other setting of the VM, one not known before the apply, and a restart" do
      expect(refusals(vm_plan(num_cpus: 4, memory: 8192))).to eq([ "change module.shop-1.vsphere_virtual_machine.this's num_cpus and memory" ])
      card = old_vm("web-1")["network_interface"].first
      expect(refusals(vm_plan(network_interface: [ card.merge("mac_address" => "00:50:56:00:00:09") ])).sole).to include("network_interface[0].mac_address")
      before = old_vm("web-1", volumes: [ Renames::VOLUME ])
      expect(refusals(rename_plan(vm: { after: before.merge("name" => "shop-1"), unknown: { "resource_pool_id" => true } })).sole).to include("resource_pool_id")
      expect(refusals(rename_plan(vm: { after: before.merge("name" => "shop-1"), unknown: { "change_version" => true, "guest_ip_addresses" => true } }))).to eq([])
      expect(refusals(vm_plan(reboot_required: true))).to eq([ "restart shop-1" ])
    end

    it "refuses another name than the one asked for, before or after" do
      expect(refusals(vm_plan(name: "shop-2"))).to eq([ "rename web-1 to shop-2" ])
      other = old_vm("renamed-by-hand", volumes: [ Renames::VOLUME ])
      expect(refusals(rename_plan(vm: { before: other, after: other.merge("name" => "shop-1") }))).to eq([ "rename renamed-by-hand to shop-1" ])
    end

    it "refuses the VM imported, a leftover copy of it, and a data source that does something" do
      values = old_vm("web-1")
      imported = planned("module.shop-1.vsphere_virtual_machine.this", "update", before: values, after: values.merge("name" => "shop-1"), importing: { "id" => "/x" })
      expect(refusals(rename_plan(vm: nil, extra: [ imported ]))).to include("import and update module.shop-1.vsphere_virtual_machine.this")
      deposed = planned("module.shop-1.vsphere_virtual_machine.this", "delete", before: values, deposed: "ab12")
      expect(refusals(rename_plan(extra: [ deposed ]))).to eq([ "delete module.shop-1.vsphere_virtual_machine.this (a leftover copy)" ])
      expect(refusals(rename_plan(extra: [ planned("module.shop-1.data.x_y.z", "create", mode: "data") ]))).to eq([ "create module.shop-1.data.x_y.z" ])
    end

    it "refuses the new record made before the old one is deleted, or anything of it but its name" do
      swapped = planned("module.shop-1.cloudflare_record.this[0]", %w[create delete], before: record_of("web-1-vm"), after: record_of("shop-1-vm"))
      expect(refusals(rename_plan(record: nil, extra: [ swapped ]))).to eq([ "create and delete module.shop-1.cloudflare_record.this[0]" ])
      expect(refusals(rename_plan(record: { after: record_of("shop-1-vm").merge("content" => "192.0.2.99", "value" => "192.0.2.99") }))).to eq([ "change module.shop-1.cloudflare_record.this[0]'s content" ])
      expect(refusals(rename_plan(record: { after: record_of("shop-1-vm").except("content", "value"), unknown: { "content" => true } })).sole).to include("content")
      expect(refusals(rename_plan(record: { after: record_of("shop-1-vm").merge("proxied" => true) })).sole).to include("proxied")
      expect(refusals(rename_plan(record: { after: record_of("shop-1-vm").merge("zone_id" => "f" * 32) })).sole).to include("zone_id")
      expect(refusals(rename_plan(record: { after: record_of("www") }))).to eq([ "replace the DNS name web-1-vm with www" ])
      expect(refusals(rename_plan(record: { before: record_of("db-1-vm") }))).to eq([ "replace the DNS name db-1-vm with shop-1-vm" ])
    end

    # As change #72 planned it: what the file leaves out reads back as "", false and [] (held_record), and is null on the new one.
    it "takes what its file leaves out for the same, but not a comment, a tag or the proxy that someone set" do
      expect(refusals(rename_plan)).to eq([])
      { "comment" => "By hand", "tags" => [ "owner:jane" ], "proxied" => true }.each do |setting, set|
        expect(refusals(rename_plan(record: { before: held_record("web-1-vm").merge(setting => set) })).sole).to start_with("change module.shop-1.cloudflare_record.this[0]'s #{setting}")
      end
      expect(refusals(rename_plan(record: { after: record_of("shop-1-vm").merge("comment" => "New") })).sole).to include("comment")
    end

    # An imported or moved instance's, whose record the provider may name whole and whose allow_overwrite it didn't read.
    it "takes an imported record by its full name" do
      before = record_of("web-1-vm.example.net").merge("allow_overwrite" => nil)
      expect(refusals(rename_plan(record: { before: }))).to eq([])
    end

    it "refuses a first plan that renames nothing" do
      expect(refusals(plan_of)).to eq([ "leave web-1's name as it is", "leave web-1-vm.example.net as it is" ])
      unmoved = planned("module.shop-1.vsphere_virtual_machine.this", "update", before: old_vm("web-1"), after: old_vm("web-1").merge("name" => "shop-1"))
      expect(refusals(rename_plan(vm: nil, extra: [ unmoved ]))).to eq([ "leave web-1's name as it is" ])
    end

    it "allows less on a plan tried again, and the record created once the old one is gone" do
      expect(refusals(plan_of, first: false)).to eq([])
      expect(refusals(rename_plan(record: nil), first: false)).to eq([])

      created = ->(**over) { planned("module.shop-1.cloudflare_record.this[0]", "create", after: record_of("shop-1-vm").merge(over.transform_keys(&:to_s))) }
      vm = { "module.shop-1.vsphere_virtual_machine.this" => old_vm("shop-1", volumes: [ Renames::VOLUME ]) }
      calls = { configuration: { "root_module" => { "module_calls" => { "shop-1" => { "source" => "../../modules/vm" } } } } }
      again = ->(change) { refusals(plan_of(change, held: vm, **calls), first: false) }
      expect(again.(created.())).to eq([])
      expect(refusals(plan_of(created.(), held: vm, **calls))).to include("create module.shop-1.cloudflare_record.this[0]")
      expect(again.(created.(content: "192.0.2.99"))).to eq([ "create module.shop-1.cloudflare_record.this[0] with the content 192.0.2.99" ])
      expect(again.(created.(name: "www"))).to eq([ "create module.shop-1.cloudflare_record.this[0] with the name www" ])
      expect(again.(created.(zone_id: "f" * 32)).sole).to include("with the zone_id")
      expect(again.(created.(content: nil)).sole).to end_with("with the content not known")
      expect(again.(created.(proxied: true))).to eq([ "create module.shop-1.cloudflare_record.this[0], through Cloudflare's proxy" ])
    end

    it "refuses a move of anything else, and other outputs" do
      strange = moved(planned("module.shop-1.vsphere_virtual_disk.x", "no-op"), "vsphere_virtual_disk.web-1_data")
      expect(refusals(rename_plan(extra: [ strange ]))).to eq([ "move vsphere_virtual_disk.web-1_data to module.shop-1.vsphere_virtual_disk.x" ])
      elsewhere = moved(planned("module.db-1.terraform_data.x", "no-op"), "module.web-1.terraform_data.x")
      expect(refusals(rename_plan(extra: [ elsewhere ]))).to eq([ "move module.web-1.terraform_data.x to module.db-1.terraform_data.x" ])
      outputs = { "web-1-ipv4" => { "actions" => %w[update] }, "db-1-ipv4" => { "actions" => %w[delete] } }
      expect(refusals(rename_plan(outputs:))).to eq([ "update output web-1-ipv4", "delete output db-1-ipv4" ])
    end

    it "allows its tunnel and Cloudflare Access to move, and refuses any change of them" do
      other = rename_change!(instance, name: "shop-2", state: "rejected")
      tunnel = { "tunnel" => { "name" => "shop-1", "tunnel_name" => "edge", "account_id" => "a" * 32, "dns_zone" => "example.net", "routes" => [] }, "moved_from" => "web-1" }
      change.update!(files: change.files + [ tunnel ])
      names = %w[tunnel_%s.cloudflare_zero_trust_tunnel_cloudflared.this tunnel_%s.random_bytes.secret access_control_%s.cloudflare_zero_trust_access_policy.bypass]
      moves = names.map { |name| moved(planned("module.#{format(name, 'shop-1')}", "no-op"), "module.#{format(name, 'web-1')}") }
      renamed = { "tunnel_web-1_credential" => { "actions" => %w[delete] }, "tunnel_shop-1_credential" => { "actions" => %w[create] } }
      expect(refusals(rename_plan(extra: moves, outputs: renamed))).to eq([])
      expect(refusals(rename_plan(outputs: renamed), change: other)).to include("delete output tunnel_web-1_credential")

      replaced = moved(planned("module.tunnel_shop-1.cloudflare_zero_trust_tunnel_cloudflared.this", %w[delete create], before: { "name" => "edge" }, after: { "name" => "shop-1" }), "module.tunnel_web-1.cloudflare_zero_trust_tunnel_cloudflared.this")
      expect(refusals(rename_plan(extra: [ replaced ]))).to eq([ "delete and create module.tunnel_shop-1.cloudflare_zero_trust_tunnel_cloudflared.this" ])
    end

    it "passes over a rebuild marker made for another instance, which changes nothing" do
      expect(refusals(rename_plan(extra: [ planned("module.db-1.terraform_data.rebuild", "create", after: { "input" => nil }) ]))).to eq([])
    end

    it "refuses a plan that isn't whole, or says something nothing here reads" do
      expect(refusals(rename_plan(errored: true)).sole).to start_with("stop before it is whole")
      expect(refusals(rename_plan(deferred_changes: [ { "resource_change" => { "address" => "module.x" } } ])).sole).to include("module.x")
    end

    it "says which root's plan is refused, that nothing was changed, and offers it again" do
      plan = rename_plan(vm: nil, extra: [ planned("module.shop-1.vsphere_virtual_machine.this", "delete", before: old_vm("web-1")) ])
      expect { described_class.new(change, first: true).check!(plan) }.to raise_error(Runs::Failure, /\Ashop's plan would delete module\.shop-1\.vsphere_virtual_machine\.this.*Nothing was changed/m) { expect(_1).to be_plan_again }
    end
  end

  describe "the network project" do
    before { rules! }

    def network(plan, first: true) = refusals(plan, key: "network", first:)

    it "allows its aliases moved and renamed, and the rule on it, in place" do
      expect(network(rename_rules_plan)).to eq([])
      expect { described_class.new(change, first: true).check!(Runs::CombinedPlan.new({ "shop" => rename_plan, "network" => rename_rules_plan })) }.not_to raise_error
      expect(network(plan_of, first: false)).to eq([])
    end

    it "refuses a create, delete or replace of any of them, and any output" do
      on = "module.access_tenant_shop.opnsense_firewall"
      [ %w[create], %w[delete], %w[delete create], %w[forget] ].each do |actions|
        [ %(#{on}_alias.hosts["shop-1"]), %(#{on}_filter.targets["t000001"]) ].each do |address|
          expect(network(plan_of(planned(address, actions, before: {}, after: {})))).to eq([ "#{actions.join(' and ')} #{address}" ])
        end
      end
      expect(network(plan_of(outputs: { "x" => { "actions" => %w[create] } }))).to eq([ "create output x" ])
    end

    it "refuses another instance's, another tenant's and everything else in the project" do
      rule = firewall_rule
      [ 'module.access_tenant_shop.opnsense_firewall_filter.targets["t000009"]', 'module.access_tenant_shop.opnsense_firewall_alias.hosts["db-1"]', 'module.access_tenant_shop.opnsense_firewall_alias.ports["shop-10/https"]',
        'module.access_tenant_other.opnsense_firewall_filter.targets["t000001"]', 'module.access_tenant_shop.opnsense_firewall_filter.egress["e000001"]', 'module.tenant["shop"].opnsense_firewall_filter.x' ].each do |address|
        expect(network(plan_of(planned(address, "update", before: rule, after: rule.merge("enabled" => false))))).to eq([ "update #{address}" ])
      end
    end

    it "refuses any setting but the ones that name it, each from the old name to the new" do
      on = "module.access_tenant_shop.opnsense_firewall"
      expect(network(rename_rules_plan(filter: { "enabled" => false }))).to eq([ %(change #{on}_filter.targets["t000001"]'s enabled) ])
      any = firewall_rule(to: "any", port: "")
      expect(network(rename_rules_plan(filter: { "filter" => any["filter"] })).sole).to include("filter.destination.net and filter.destination.port")
      expect(network(rename_rules_plan(hosts: { "content" => [ "db-1-vm.example.net" ] })).sole).to include("content")
      expect(network(rename_rules_plan(hosts: { "content" => [ "shop-1-vm.example.net", "db-1-vm.example.net" ] })).sole).to include("content")
      expect(network(rename_rules_plan(hosts: { "name" => "opw_other" })).sole).to include("name")
      expect(network(rename_rules_plan(hosts: { "type" => "network" })).sole).to include("type")
    end

    it "allows what another rail reaches on it, in place, and no other instance's (RAILS-CREATE)" do
      files = change.files.deep_dup
      files.find { _1["tenant_access"] }["tenant_access"]["state"]["openings"] = [ { "id" => "o000001", "from" => "shop/public", "vm" => "shop-1", "port" => "https" }, { "id" => "o000002", "from" => "shop/public", "vm" => "db-1", "port" => "https" } ]
      change.update_columns(files:)
      file = Generated::TenantAccessFile
      opening = ->(id) { planned(%(module.access_tenant_shop.opnsense_firewall_filter.openings["#{id}"]), "update", before: firewall_rule(to: file.host_alias("web-1"), port: file.port_alias("web-1", "https")), after: firewall_rule(to: file.host_alias("shop-1"), port: file.port_alias("shop-1", "https"))) }
      expect(network(rename_rules_plan(extra: [ opening.("o000001") ]))).to eq([])
      expect(network(rename_rules_plan(extra: [ opening.("o000002") ]))).to eq([ %(update module.access_tenant_shop.opnsense_firewall_filter.openings["o000002"]) ])
    end

    it "refuses a setting that isn't known before the apply" do
      file = Generated::TenantAccessFile
      alias_change = planned('module.access_tenant_shop.opnsense_firewall_alias.hosts["shop-1"]', "update", before: firewall_alias(file.host_alias("web-1"), "web-1-vm.example.net"),
                                                                                                         after: firewall_alias(file.host_alias("shop-1"), nil).except("content"), unknown: { "content" => true })
      expect(network(plan_of(alias_change)).sole).to include("content")
    end

    it "refuses an alias moved to another key" do
      strange = moved(planned('module.access_tenant_shop.opnsense_firewall_alias.hosts["db-1"]', "no-op"), 'module.access_tenant_shop.opnsense_firewall_alias.hosts["web-1"]')
      other = moved(planned('module.access_tenant_shop.opnsense_firewall_alias.hosts["shop-1"]', "no-op"), 'module.access_tenant_shop.opnsense_firewall_alias.hosts["db-1"]')
      expect(network(plan_of(strange, other)).size).to eq(2)
    end

    it "follows rules from it, in another tenant, and a port forward to it" do
      new_tenant!("app", root_written: true)
      rules!("app", vms: { "db-1" => { "host" => "db-1-vm.example.net", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } },
                    rules: [ { "id" => "r000002", "from" => "instance", "source" => "web-1", "source_host" => "web-1-vm.example.net", "source_network" => "public", "targets" => [ { "id" => "t000002", "vm" => "db-1", "port" => "postgres" } ] } ])
      file = Generated::TenantAccessFile
      source = file.source_alias("db-1", "t000002")
      followed = planned('module.access_tenant_app.opnsense_firewall_alias.sources["t000002"]', "update", before: firewall_alias(source, "web-1-vm.example.net"), after: firewall_alias(source, "shop-1-vm.example.net", description: "opw app rule"))
      forward = planned('module.access_tenant_shop.opnsense_firewall_nat_port_forward.internet["t000001"]', "update", before: port_forward(port: "8443", target: file.host_alias("web-1"), target_port: "443"),
                                                                                                                      after: port_forward(port: "8443", target: file.host_alias("shop-1"), target_port: "443"))
      expect(change.reload.rename_roots).to eq(%w[shop network])
      expect(network(plan_of(followed, forward))).to eq([])
      moved_port = planned(forward["address"], "update", before: port_forward(port: "8443", target: "a", target_port: "443"), after: port_forward(port: "9443", target: "a", target_port: "443"))
      expect(network(plan_of(moved_port)).sole).to include("destination.port")
    end

    it "refuses everything moved when only the DNS name changes" do
      dns_only = rename_change!(instance, name: "web-1", dns_label: "store", state: "rejected")
      expect(refusals(rename_rules_plan, key: "network", change: dns_only)).not_to be_empty
      file = Generated::TenantAccessFile.host_alias("web-1")
      followed = planned('module.access_tenant_shop.opnsense_firewall_alias.hosts["web-1"]', "update", before: firewall_alias(file, "web-1-vm.example.net"), after: firewall_alias(file, "store.example.net"))
      expect(refusals(plan_of(followed), key: "network", change: dns_only)).to eq([])
    end
  end
end
