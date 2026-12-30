require "rails_helper"

# What a change's page says it does, made from the checked plan (CHANGE-PAGE). An operator approves on it, so these pin
# that nothing the plan would do is ever left out, that no sensitive value is read, and what each kind says.
RSpec.describe Runs::ChangeSummary do
  let(:operator) { create(:operator) }

  # A change of a kind, with only what the summary reads of it.
  def change(kind, name: "web-1", root: "legacy/fleet", files: [ { "write" => { "name" => name } } ], path: "tf-config/projects/fleet/instance_#{name}.tf", **rest)
    ChangeRequest.new(kind:, root:, files:, target_path: path, title: "A change", **rest)
  end

  def summary(change, plan, **) = described_class.for(change, plan, **)

  def rows(facts) = facts["rows"].map { [ _1["label"], *_1["was"], _1["value"], *_1["note"], *_1["lines"] ] }

  def effects(facts) = facts["effects"].map { _1["text"] }

  def vm(name) = "module.#{name}.vsphere_virtual_machine.this"

  def record_of(name) = "module.#{name}.cloudflare_record.this[0]"

  def resize_of(name, **after) = planned(vm(name), "update", before: old_vm(name), after: old_vm(name).merge(after.transform_keys(&:to_s)))

  describe "what it never leaves out" do
    let(:resize) { change("resize") }

    it "says nothing else changes only when every action of the plan has a rule" do
      facts = summary(resize, plan_of(resize_of("web-1", num_cpus: 4)))
      expect(facts).to include("complete" => true, "also" => [], "nothing" => false, "destroys" => false, "power_off" => [ "web-1" ])
      expect(rows(facts)).to eq([ [ "web-1's vCPU", "2", "4" ] ])
      expect(effects(facts)).to eq([ "web-1 restarts" ])
    end

    it "says of one that is off that it is turned on for this and then off again, not that it restarts" do
      off = planned(vm("web-1"), "update", before: old_vm("web-1", power: "off"), after: old_vm("web-1", power: "off").merge("num_cpus" => 4))
      plan = plan_of(off, resize_of("cache-1", memory: 8192))
      expect(plan.found_off).to eq(%w[web-1])
      expect(Runs::CombinedPlan.new("app" => plan, "network" => plan_of).found_off).to eq(%w[web-1])
      expect(effects(summary(resize, plan))).to eq([ "cache-1 restarts", "web-1 is off. It is turned on for this, then off again" ])
    end

    it "lists another instance's change in full, and names it among those that restart" do
      facts = summary(resize, plan_of(resize_of("web-1", num_cpus: 4), resize_of("cache-1", memory: 8192)))
      expect(facts["complete"]).to be(false)
      expect(facts["also"]).to eq([ { "address" => vm("cache-1"), "root" => "fleet (Legacy)", "action" => "updated in place", "changes" => [ { "name" => "memory", "was" => "4096", "value" => "8192" } ] } ])
      expect(effects(facts)).to eq([ "web-1 and cache-1 restart" ])
      expect(facts["power_off"]).to eq(%w[web-1 cache-1])
    end

    it "lists only the settings its rows don't say, of its own action" do
      facts = summary(resize, plan_of(resize_of("web-1", num_cpus: 4, cpu_hot_add_enabled: true, brand_new_setting: "x")))
      expect(rows(facts)).to eq([ [ "web-1's vCPU", "2", "4" ] ])
      expect(facts["complete"]).to be(false)
      expect(facts["also"].sole["changes"]).to eq([ { "name" => "cpu_hot_add_enabled", "was" => "none", "value" => "true" },
                                                    { "name" => "brand_new_setting", "note" => "a value not shown here" } ])
    end

    it "lists an unknown resource type, an action Terraform may add, a leftover copy, a data source that isn't only read, an output and a section it doesn't read" do
      facts = summary(resize, plan_of(
        planned("module.web-1.brand_new_thing.this", "create", after: { "size" => 3, "empty" => nil, "off" => false }, unknown: { "id" => true }),
        planned(vm("web-1"), "defragment", before: old_vm("web-1"), after: old_vm("web-1")),
        planned("module.web-1.vsphere_virtual_machine.this", "delete", before: old_vm("web-1"), deposed: "0a1b2c3d"),
        planned("data.vsphere_host.this", "create", after: { "name" => "h" }, mode: "data"),
        planned("module.web-1.cloudflare_record.this[0]", %w[create delete], before: record("web-1-vm"), after: record("web-1-vm")),
        planned("module.db-1.vsphere_virtual_machine.this", "forget", before: old_vm("db-1")),
        planned("module.db-2.vsphere_virtual_machine.this", "no-op", before: old_vm("db-2"), after: old_vm("db-2"), importing: { "id" => "x" }),
        outputs: { "surprise" => { "actions" => [ "create" ], "after" => "a value" }, "web-1-ipv4" => { "actions" => [ "update" ] }, "same" => { "actions" => [ "no-op" ] } },
        deferred_changes: [ { "resource_change" => { "address" => "module.web-1.later.this" } }, "odd" ]
      ))
      expect(facts["complete"]).to be(false)
      expect(facts["destroys"]).to be(true)
      expect(facts["also"].map { [ _1["address"], _1["action"] ] }).to eq([
        [ "module.web-1.brand_new_thing.this", "created" ], [ vm("web-1"), "defragment" ], [ vm("web-1"), "deleted (a leftover copy)" ], [ "data.vsphere_host.this", "created" ],
        [ record_of("web-1"), "created again, then the old one deleted" ], [ vm("db-1"), "no longer managed, and left as it is" ], [ vm("db-2"), "imported" ],
        [ "output surprise", "created" ], [ "module.web-1.later.this", "deferred changes" ], [ "", "deferred changes" ]
      ])
      expect(facts["also"].first["changes"]).to eq([ { "name" => "size", "note" => "a value not shown here" }, { "name" => "off", "note" => "a value not shown here" } ])
      expect(facts.to_json).not_to include("a value\"")
    end

    it "says a setting that is emptied is none, whatever it held" do
      cleared = planned("module.other.vsphere_virtual_disk.x", "update", before: { "type" => "thin", "datastore" => { "a" => 1 } }, after: { "type" => "", "datastore" => {} })
      expect(summary(resize, plan_of(cleared))["also"].sole["changes"]).to eq([ { "name" => "type", "was" => "thin", "value" => "none" }, { "name" => "datastore.a", "was" => "1", "value" => "none" } ])
      made = planned("module.other.vsphere_virtual_disk.x", "update", before: { "datastore" => nil }, after: { "datastore" => {} })
      expect(summary(resize, plan_of(made))["also"].sole["changes"]).to eq([ { "name" => "datastore", "was" => "none", "value" => "none" } ])
    end

    it "describes nothing for a kind it has no rules for" do
      facts = summary(change("agent_version"), plan_of(resize_of("web-1", num_cpus: 4)))
      expect(facts).to include("rows" => [], "complete" => false)
      expect(facts["also"].size).to eq(1)
    end

    it "never lets a delete or a replace pass quietly: one rule or one DNS record is enough" do
      rule = 'module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]'
      expect(summary(change("access", root: "network"), plan_of(planned(rule, "delete", before: firewall_rule)))["destroys"]).to be(true)
      expect(summary(change("retire"), plan_of(planned(record_of("web-1"), "delete", before: record("web-1-vm"))))["destroys"]).to be(true)
      expect(summary(resize, plan_of(resize_of("web-1", num_cpus: 4), planned(record_of("db-1"), %w[delete create], before: record("a"), after: record("b"))))["destroys"]).to be(true)
      expect(summary(resize, plan_of(outputs: { "gone" => { "actions" => [ "delete" ] } }))["destroys"]).to be(true)
    end

    it "says nothing changes for a plan with nothing in it, and accounts for the rebuild record a first plan adds" do
      expect(summary(resize, plan_of)).to include("nothing" => true, "complete" => true)
      marker = ->(name) { planned("module.#{name}.terraform_data.rebuild", "create", after: { "input" => nil }, unknown: { "id" => true, "output" => true }) }
      facts = summary(resize, plan_of(marker.("db-1"), marker.("db-2")))
      expect(facts).to include("nothing" => false, "complete" => true)
      expect(effects(facts)).to eq([ "db-1 and db-2 get a record for later rebuilds, which changes nothing on them" ])
      expect(effects(summary(resize, plan_of(marker.("db-1"))))).to eq([ "db-1 gets a record for later rebuilds, which changes nothing on it" ])
      odd = planned("module.db-1.terraform_data.rebuild", "create", after: { "input" => nil, "triggers_replace" => "x" })
      expect(summary(resize, plan_of(odd))["also"].sole["changes"]).to eq([ { "name" => "triggers_replace", "note" => "a value not shown here" } ])
    end
  end

  describe "what its own plan says about itself" do
    let(:resize) { change("resize") }
    let(:resized) { resize_of("web-1", num_cpus: 4) }

    it "is never complete on a plan that stopped, or that leaves some for later" do
      expect(summary(resize, plan_of(resized, errored: true))["also"]).to eq([ { "address" => "The plan", "root" => "fleet (Legacy)", "action" => "isn't complete: Terraform stopped before it planned everything", "changes" => [] } ])
      expect(summary(resize, plan_of(resized, complete: false))).to include("complete" => false, "also" => [ include("action" => "isn't complete: Terraform left some of it for a later plan") ])
      expect(summary(resize, plan_of(resized, errored: false, complete: true))["complete"]).to be(true)
      expect(summary(resize, plan_of(complete: false))).to include("complete" => false, "nothing" => false)
    end

    it "lists what changed outside Terraform on what it acts on, but not what the plan sets again or only the provider keeps" do
      drifted = lambda do |address, after, actions = "update"|
        planned(address, actions, before: old_vm("web-1"), after: after && old_vm("web-1").merge(after))
      end
      facts = summary(resize, plan_of(resized, resource_drift: [ drifted.(vm("web-1"), { "memory" => 8192, "num_cpus" => 1, "power_state" => "off" }), drifted.(vm("db-1"), { "memory" => 1 }) ]))
      expect(facts["also"]).to eq([ { "address" => vm("web-1"), "root" => "fleet (Legacy)", "action" => "was changed outside Terraform", "own" => true, "changes" => [ { "name" => "memory", "was" => "4096", "value" => "8192" } ] } ])
      expect(facts["complete"]).to be(false)
      expect(summary(resize, plan_of(resized, resource_drift: [ drifted.(vm("web-1"), { "power_state" => "off" }) ]))["complete"]).to be(true)
      unset = drifted.(vm("web-1"), { "pci_device_id" => [], "annotation" => "" }).tap { _1["change"]["before"].merge!("pci_device_id" => nil, "annotation" => nil) }
      expect(summary(resize, plan_of(resized, resource_drift: [ unset ]))).to include("complete" => true, "also" => [])
      unset["change"]["after"]["pci_device_id"] = [ "0000:03:00.0" ]
      expect(summary(resize, plan_of(resized, resource_drift: [ unset ]))["also"].sole["changes"].map { _1["name"] }).to eq([ "pci_device_id" ])
      gone = summary(resize, plan_of(resized, resource_drift: [ drifted.(vm("web-1"), nil, "delete") ]))
      expect(gone["also"].sole).to include("action" => "was deleted outside Terraform", "changes" => [])
    end

    it "mentions a record that only moves" do
      moved = planned(vm("web-1"), "no-op", before: old_vm("web-1"), after: old_vm("web-1")).merge("previous_address" => "module.web-1.vsphere_virtual_machine.vm")
      facts = summary(resize, plan_of(moved))
      expect(effects(facts)).to eq([ "1 record in Terraform's state is renamed, which changes nothing else" ])
      two = summary(resize, plan_of(moved, moved.merge("address" => record_of("web-1"))))
      expect(effects(two)).to eq([ "2 records in Terraform's state are renamed, which changes nothing else" ])
    end

    it "lists an update that says nothing of what it changes, and marks what is the change's own" do
      facts = summary(resize, plan_of(planned(vm("web-1"), "update", before: old_vm("web-1"), after: old_vm("web-1")), planned(vm("db-1"), "update", before: old_vm("db-1"), after: old_vm("db-1").merge("memory" => 1))))
      expect(facts["also"].map { _1.slice("address", "own") }).to eq([ { "address" => vm("web-1"), "own" => true }, { "address" => vm("db-1") } ])
    end
  end

  describe "sensitive values" do
    let(:secret) { "s3cret-value-1234" }

    it "never holds one, wherever the plan marks it: the setting, a part of it, or all it is in" do
      [ { "annotation" => true, "num_cpus" => true }, { "disk" => [ { "label" => true } ] }, true ].each do |mask|
        after = old_vm("cache-1").merge("num_cpus" => secret, "annotation" => secret, "disk" => [ vm_disk(secret, 40) ])
        facts = summary(change("resize"), plan_of(planned(vm("cache-1"), "update", before: old_vm("cache-1"), after:, sensitive: mask)))
        hidden = facts["also"].sole["changes"].select { _1["note"] == "a hidden value" }.map { _1["name"] }
        expect(hidden).to eq({ 0 => %w[num_cpus annotation], 1 => [ "disk[0].label" ], 2 => [ "num_cpus", "disk[0].label", "annotation" ] }.fetch([ Hash, TrueClass ].index(mask.class) == 1 ? 2 : (mask.key?("disk") ? 1 : 0)))
      end
    end

    it "says a hidden value for a described setting too, and hides an unmarked one it doesn't know to be harmless" do
      own = planned(vm("web-1"), "update", before: old_vm("web-1"), after: old_vm("web-1").merge("num_cpus" => secret), sensitive: { "num_cpus" => true })
      facts = summary(change("resize"), plan_of(own))
      expect(rows(facts)).to eq([ [ "web-1's vCPU", "a hidden value", "a hidden value" ] ])
      expect(facts["also"].sole["changes"]).to eq([ { "name" => "num_cpus", "note" => "a hidden value" } ]) # what it says is the same before and after
      other = planned("module.web-1.password_thing.this", "update", before: { "token" => "old-#{secret}" }, after: { "token" => secret })
      text = planned('module.dns.cloudflare_record.verify[0]', "update", before: record("a", type: "TXT", content: "old"), after: record("a", type: "TXT", content: secret))
      config = planned(vm("db-1"), "update", before: old_vm("db-1"), after: old_vm("db-1").merge("extra_config" => { "guestinfo.token" => secret }))
      facts = summary(change("resize"), plan_of(own, other, text, config))
      expect(facts["also"].flat_map { _1["changes"] }.map { [ _1["name"], _1["note"] ] }).to eq([
        [ "num_cpus", "a hidden value" ], [ "token", "a value not shown here" ], [ "content", "a value not shown here" ], [ "value", "a value not shown here" ],
        [ "extra_config.guestinfo.token", "a value not shown here" ]
      ])
      expect(facts.to_json).not_to include(secret)
    end

    it "doesn't name a disk by a hidden label, or read an alias the state marks" do
      facts = summary(change("resize"), plan_of(planned(vm("web-1"), "update", before: old_vm("web-1"), after: old_vm("web-1").merge("disk" => [ vm_disk(secret, 40) ]), sensitive: { "disk" => [ { "label" => true } ] })))
      expect(facts["also"].sole["changes"]).to eq([ { "name" => "disk[0].label", "note" => "a hidden value" } ])
      rule = planned('module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]', "create", after: firewall_rule(source: "opw_src", to: "10.0.0.1", port: "22"))
      plan = plan_of(rule, held: { "opnsense_firewall_alias.owners" => firewall_alias("opw_src", secret) })
      plan.instance_variable_get(:@plan).values_at("prior_state", "planned_values").each { |part| part.dig("values", "root_module").to_h.fetch("resources", part.dig("root_module", "resources")).each { _1["sensitive_values"] = { "content" => true } if _1["type"] == "opnsense_firewall_alias" } }
      facts = summary(change("access", root: "network", path: "tf-config/projects/network/access_tenant_shop.tf"), plan)
      expect(rows(facts).sole[1]).to eq("a hidden value → 10.0.0.1, arriving from opt5")
      expect(facts.to_json).not_to include(secret)
    end

    it "treats disks it may not read as undescribed" do
      grown = old_vm("web-1").merge("disk" => [ vm_disk("disk0", 60) ])
      facts = summary(change("resize"), plan_of(planned(vm("web-1"), "update", before: old_vm("web-1"), after: grown, sensitive: { "disk" => [ { "size" => true } ] })))
      expect(facts).to include("rows" => [], "complete" => false)
      expect(facts["also"].sole["changes"]).to eq([ { "name" => "disk[disk0].size", "note" => "a hidden value" } ])
    end
  end

  describe "instances" do
    let(:request) { change("request", files: [ { "write" => { "name" => "web-1" } }, { "services" => { "name" => "web-1" } } ]) }
    let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
    let(:create_vm) { planned(vm("web-1"), "create", after: new_vm("web-1", volumes: %w[volumes/web-1/data.vmdk volumes/old-1/logs.vmdk]), unknown: ChangePlans::NEW_VM_LATER) }
    let(:create_record) { planned(record_of("web-1"), "create", after: record("web-1-vm").except("content", "value"), unknown: { "content" => true, "value" => true, "id" => true, "metadata" => true }) }
    let(:create_volume) { planned("vsphere_virtual_disk.web-1_data", "create", after: volume_file("volumes/web-1/data.vmdk", 50), unknown: { "id" => true }) }

    it "describes a request: size, image, address, new and attached volumes, and the services its commit installs" do
      Image.create!(version: "debian13-1.0.0", family: "debian13", state: "built", build_run_id: Run.create!(job_type: "image_build", state: "succeeded", **Run.starter_columns(operator)).id, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                    built_at: Time.current, ova_path: "/rails/storage/images/debian13-1.0.0.ova")
      services = described_class::ServiceRules::Facts.new(before: nil, after: { "docker" => {}, "postgres" => { "app_databases" => %w[app jobs], "app_password" => { "secret" => "APP_PASSWORD" }, "data_volume" => "data" } }, catalog:, recaps: [])
      facts = summary(request, plan_of(create_vm, create_record, create_volume, held: { "vsphere_virtual_disk.old-1_logs" => volume_file("volumes/old-1/logs.vmdk", 10) },
                                                                               outputs: { "web-1-ipv4" => { "actions" => [ "create" ], "after_unknown" => true } }), services:)
      expect(rows(facts)).to eq([
        [ "New instance", "web-1", "2 vCPU, 4 GB memory, 40 GB system disk, on the private network" ], [ "System", "Debian 13", "Image debian13-1.0.0" ],
        [ "Attached volume", "logs, 10 GB", "With what's on it, from old-1" ], [ "Address", "web-1-vm.example.net" ], [ "New volume", "data, 50 GB" ],
        [ "Installs", "Docker" ], [ "Installs", "PostgreSQL", "Databases: app, jobs", "Application user's password: secret APP_PASSWORD", "Data directory on volume data" ]
      ])
      expect(facts).to include("complete" => true, "also" => [], "destroys" => false, "effects" => [])
      expect(facts.to_json).not_to include("c2VjcmV0")
    end

    it "has nothing left to list for a new instance without a volume, whose disk IDs are on from the start as every one's" do
      create = ->(**over) { summary(request, plan_of(planned(vm("web-1"), "create", after: new_vm("web-1", **over), unknown: ChangePlans::NEW_VM_LATER), create_record)) }
      expect(create.call).to include("complete" => true, "also" => [])
      expect(create.call(enable_disk_uuid: false)).to include("complete" => true, "also" => [])
      off = summary(request, plan_of(planned(vm("web-1"), "create", after: new_vm("web-1", volumes: %w[volumes/web-1/data.vmdk], enable_disk_uuid: false), unknown: ChangePlans::NEW_VM_LATER), create_volume))
      expect(off["also"].sole["changes"]).to eq([ { "name" => "enable_disk_uuid", "value" => "false" } ])
    end

    it "lists a new instance with a setting nobody chose, one in another module, and says what it can of an unknown image" do
      odd = planned(vm("web-1"), "create", after: new_vm("web-1", wait_for_guest_net_routable: false, image: nil), unknown: ChangePlans::NEW_VM_LATER)
      expect(summary(request, plan_of(odd))["also"].sole["changes"]).to eq([ { "name" => "wait_for_guest_net_routable", "value" => "false" } ]) # its rows say the rest
      expect(rows(summary(request, plan_of(planned(vm("web-1"), "create", after: new_vm("web-1", image: nil), unknown: ChangePlans::NEW_VM_LATER)))).last).to eq([ "System", "Unknown" ])
      two = planned(vm("web-1"), "create", after: new_vm("web-1", "disk" => [ vm_disk("a", 1), vm_disk("b", 1) ]))
      expect(summary(request, plan_of(two, planned(record_of("db-1"), "create", after: record("db-1-vm")), planned(record_of("web-1"), "create", after: record("web-1-vm", type: "CNAME")),
                                      planned("vsphere_virtual_disk.web-1_data", "create", after: volume_file("volumes/web-1/data.vmdk", 5).merge("adapter_type" => "ide"))))["also"].size).to eq(4)
    end

    it "lists a new instance on a network nothing looked up, and a volume that isn't its own" do
      elsewhere = new_vm("web-1").tap { _1["network_interface"].first["network_id"] = "net-unknown" }
      facts = summary(request, plan_of(planned(vm("web-1"), "create", after: elsewhere, unknown: ChangePlans::NEW_VM_LATER)))
      expect(facts["also"].sole["changes"]).to include("name" => "network_interface[0].network_id", "value" => "net-unknown")
      public_one = new_vm("web-1").tap { _1["network_interface"].first["network_id"] = "net-public" }
      expect(rows(summary(request, plan_of(planned(vm("web-1"), "create", after: public_one, unknown: ChangePlans::NEW_VM_LATER)))).first.last).to end_with("on the public network")

      %w[volumes/db-1/data.vmdk volumes/web-1/deep/data.vmdk elsewhere/data.vmdk].each do |path|
        other = summary(request, plan_of(planned("vsphere_virtual_disk.db-1_data", "create", after: volume_file(path, 50))))
        expect(other).to include("rows" => [], "complete" => false), path
      end
      expect(summary(change("volume_add"), plan_of(planned("vsphere_virtual_disk.db-1_data", "create", after: volume_file("volumes/db-1/data.vmdk", 50))))).to include("rows" => [], "complete" => false)
    end

    it "describes a resize of memory and the system disk, and its address read again after it" do
      after = old_vm("web-1", memory: 1536, disk: 60)
      facts = summary(change("resize"), plan_of(planned(vm("web-1"), "update", before: old_vm("web-1"), after:, unknown: { "default_ip_address" => true, "disk" => [ { "uuid" => true } ] }),
                                                planned(record_of("web-1"), "update", before: record("web-1-vm.example.net"), after: record("web-1-vm.example.net").except("content", "value"), unknown: { "content" => true, "value" => true, "modified_on" => true })))
      expect(rows(facts)).to eq([ [ "web-1's memory", "4 GB", "1536 MB" ], [ "web-1's system disk", "40 GB", "60 GB" ], [ "web-1-vm.example.net", "192.0.2.10", "known once it's done" ] ])
      expect(facts["complete"]).to be(true)
      grow = summary(change("resize"), plan_of(planned(vm("web-1"), "update", before: old_vm("web-1"), after: old_vm("web-1", disk: 60))))
      expect(grow).to include("complete" => true, "effects" => [], "power_off" => [])
    end

    it "lists a resize that does anything else to a disk" do
      [ [ vm_disk("disk0", 30) ], [ vm_disk("disk0", 40).merge("disk_mode" => "independent") ], [ vm_disk("disk0", 40), vm_volume("volumes/web-1/x.vmdk", 1) ], [],
        [ vm_disk("disk0", 40), vm_disk("disk0", 40) ] ].each do |disks|
        expect(summary(change("resize"), plan_of(planned(vm("web-1"), "update", before: old_vm("web-1"), after: old_vm("web-1").merge("disk" => disks))))["complete"]).to be(false)
      end
      expect(summary(change("resize"), plan_of(planned("module.web-1.random_bytes.secret", "create", after: { "length" => 32 })))["complete"]).to be(false)
    end

    it "describes a retire: what is erased, what goes with it and which volumes stay" do
      retire = change("retire", files: [ { "delete" => "tf-config/projects/fleet/instance_web-1.tf" } ])
      facts = summary(retire, plan_of(
        planned(vm("web-1"), "delete", before: old_vm("web-1", volumes: %w[volumes/web-1/data.vmdk])), planned(record_of("web-1"), "delete", before: record("web-1-vm")),
        planned("module.web-1.terraform_data.rebuild", "delete", before: { "input" => nil }),
        planned("module.tunnel_web-1.cloudflare_zero_trust_tunnel_cloudflared.this", "delete", before: { "name" => "lab", "secret" => "x" }, sensitive: { "secret" => true }),
        planned("module.tunnel_web-1.random_bytes.secret", "delete", before: { "length" => 32 }),
        planned('module.tunnel_web-1.cloudflare_record.route["app.example.net"]', "delete", before: record("app.example.net", type: "CNAME")),
        planned('module.access_control_web-1.cloudflare_zero_trust_access_application.host["app.example.net"]', "delete", before: { "domain" => "app.example.net" }),
        planned('module.access_control_web-1.cloudflare_zero_trust_access_policy.allow["office"]', "delete", before: { "name" => "op-works: office" }),
        held: { "vsphere_virtual_disk.web-1_data" => volume_file("volumes/web-1/data.vmdk", 50) },
        outputs: { "web-1-ipv4" => { "actions" => [ "delete" ] }, "tunnel_web-1_credential" => { "actions" => [ "delete" ], "before_sensitive" => true } }
      ))
      expect(rows(facts)).to eq([ [ "Instance", "web-1", "Deleted" ], [ "Address", "web-1-vm.example.net", "Deleted" ], [ "Tunnel", "lab", "Deleted" ], [ "Hostname", "app.example.net", "Deleted" ],
                                  [ "app.example.net", "Protected", "No longer protected" ] ])
      expect(effects(facts)).to eq([ "app.example.net stops working", "web-1 and its system disk are erased, for good", "The tunnel is deleted in Cloudflare", "app.example.net is open to anyone who can reach it",
                                     "Kept: volume data, 50 GB" ])
      expect(facts).to include("complete" => true, "destroys" => true)
    end

    it "doesn't say a volume is kept when the plan touches it, and lists what a retire never does" do
      retire = change("retire", files: [ { "delete" => "tf-config/projects/fleet/instance_web-1.tf" } ])
      facts = summary(retire, plan_of(planned(vm("web-1"), "delete", before: old_vm("web-1", volumes: %w[volumes/web-1/data.vmdk])),
                                      planned("vsphere_virtual_disk.web-1_data", "delete", before: volume_file("volumes/web-1/data.vmdk", 50)),
                                      planned("module.tunnel_web-1.random_bytes.secret", "create", after: { "length" => 32 }), planned("module.tunnel_web-1.odd_thing.x", "delete", before: {}),
                                      planned('module.tunnel_web-1.cloudflare_record.route["x"]', "delete", before: {})))
      expect(effects(facts)).to eq([ "web-1 and its system disk are erased, for good" ])
      expect(facts["also"].size).to eq(4)
      hidden = summary(retire, plan_of(planned(vm("web-1"), "delete", before: old_vm("web-1"), sensitive: true)))
      expect(hidden["also"].size).to eq(1)
    end
  end

  describe "a rebuild" do
    it "says that one that is off is turned off again" do
      off = summary(rebuild, plan_of(marker, planned(vm("db-1"), %w[delete create], before: before.merge("power_state" => "off"), after:, unknown: ChangePlans::NEW_VM_LATER), new_address, held:))
      expect(effects(off)).to include("db-1 is off. It is turned on for this, then off again")
    end

    let(:volume) { "volumes/db-1/data.vmdk" }
    let(:rebuild) { change("rebuild", name: "db-1", rebuild_data_lost: [ "Docker data root" ]) }
    let(:before) { old_vm("db-1", volumes: [ volume ]).tap { _1["network_interface"] = [ _1["network_interface"].first.merge("mac_address" => "00:0c:29:aa:bb:cc", "use_static_mac" => false) ] } }
    let(:after) { new_vm("db-1", volumes: [ volume ], image: "/rails/storage/images/debian13-1.1.0.ova") }
    let(:marker) { planned("module.db-1.terraform_data.rebuild", "update", before: { "input" => nil }, after: { "input" => "7" }, unknown: { "output" => true }) }
    let(:held) { { "vsphere_virtual_disk.db-1_data" => volume_file(volume, 100) } }
    let(:new_address) { planned(record_of("db-1"), "update", before: record("db-1-vm"), after: record("db-1-vm").except("content", "value"), unknown: { "content" => true, "value" => true }) }

    def replaced(after) = planned(vm("db-1"), %w[delete create], before:, after:, unknown: ChangePlans::NEW_VM_LATER)

    it "says the system disk is lost, what was on it, and that the volumes are kept" do
      facts = summary(rebuild, plan_of(marker, replaced(after), new_address, held:, outputs: { "db-1-ipv4" => { "actions" => [ "update" ] } }))
      expect(rows(facts)).to eq([ [ "db-1's image", "/rails/storage/images/debian13-1.0.0.ova", "/rails/storage/images/debian13-1.1.0.ova" ], [ "db-1's network card", "00:0c:29:aa:bb:cc", "00:50:56:00:00:01" ], [ "db-1-vm.example.net", "192.0.2.10", "known once it's done" ] ])
      expect(effects(facts)).to eq([ "db-1's IP address may change", "db-1 is down until it's done", "db-1 is replaced: everything on its system disk is erased, for good, Docker data root included",
                                     "Kept: volume data, 100 GB" ])
      expect(facts).to include("complete" => true, "destroys" => true)
    end

    it "shows a size that changes with it, and lists one that leaves a volume off, resets a setting or is another's" do
      bigger = summary(rebuild, plan_of(marker, replaced(after.merge("num_cpus" => 4, "disk" => [ vm_disk("disk0", 60), after["disk"].last ])), held:))
      expect(rows(bigger)).to include([ "db-1's vCPU", "2", "4" ], [ "db-1's system disk", "40 GB", "60 GB" ])
      expect(bigger["complete"]).to be(true)
      expect(summary(rebuild, plan_of(marker, replaced(new_vm("db-1")), held:))["complete"]).to be(false)
      before["cpu_hot_add_enabled"] = true
      reset = summary(rebuild, plan_of(marker, replaced(after.merge("cpu_hot_add_enabled" => false)), held:))
      expect(reset["also"].sole["changes"]).to include("name" => "cpu_hot_add_enabled", "was" => "true", "value" => "false")
      expect(summary(rebuild, plan_of(planned(vm("web-1"), %w[delete create], before: old_vm("web-1"), after: new_vm("web-1"))))["complete"]).to be(false)
      expect(summary(rebuild, plan_of(planned(vm("db-1"), %w[delete create], before:, after:, sensitive: true)))["complete"]).to be(false)
    end

    it "lists a replace without what only the provider keeps, and gives an image it doesn't know its whole path" do
      facts = summary(rebuild, plan_of(planned(vm("web-1"), %w[delete create], before: old_vm("web-1"), after: new_vm("web-1", cpus: 4), unknown: ChangePlans::NEW_VM_LATER)))
      names = facts["also"].sole["changes"].map { _1["name"] }
      expect(names).to include("num_cpus")
      expect(names).not_to include("id", "uuid", "moid", "power_state", "default_ip_address", "disk[disk0].uuid")
      elsewhere = summary(rebuild, plan_of(marker, replaced(after.deep_dup.tap { _1["ovf_deploy"].first["local_ovf_path"] = "/elsewhere/debian13-1.0.0.ova" }), held:))
      expect(rows(elsewhere)).to include([ "db-1's image", "/rails/storage/images/debian13-1.0.0.ova", "/elsewhere/debian13-1.0.0.ova" ])
      expect(elsewhere["complete"]).to be(true)
    end

    it "says a network it moves to, and lists one nothing looked up, a guest type or a note it loses" do
      on = ->(id) { after.deep_dup.tap { |values| values["network_interface"].first["network_id"] = id } }
      facts = summary(rebuild, plan_of(marker, replaced(on.("net-public")), held:))
      expect(rows(facts)).to include([ "db-1's network", "the private network", "the public network" ])
      expect(facts["complete"]).to be(true)
      facts = summary(rebuild, plan_of(marker, replaced(on.("net-unknown")), held:))
      expect(facts["also"].sole["changes"]).to include("name" => "network_interface[0].network_id", "was" => "net-1", "value" => "net-unknown")
      expect(rows(summary(rebuild, plan_of(marker, replaced(after.merge("guest_id" => "other64Guest")), held:)))).to include([ "db-1's guest type", "debian11_64Guest", "other64Guest" ])
      before["annotation"] = "keep me"
      noted = summary(rebuild, plan_of(marker, planned(vm("db-1"), %w[delete create], before:, after: after.except("annotation"), unknown: ChangePlans::NEW_VM_LATER.merge("annotation" => true)), held:))
      expect(noted["also"].sole["changes"]).to include("name" => "annotation", "note" => "a value not shown here")
    end

    it "says that approving a plan with nothing for the instance still sets it up" do
      facts = summary(rebuild, plan_of(held: { vm("db-1") => after }))
      expect(effects(facts)).to eq([ "db-1 is rebuilt already. Approving sets up its volumes and services." ])
      expect(facts).to include("nothing" => false, "complete" => true)
    end

    it "says a plan that finishes one only creates the instance again" do
      facts = summary(rebuild, plan_of(planned(vm("db-1"), "create", after:, unknown: ChangePlans::NEW_VM_LATER), planned(record_of("db-1"), "create", after: record("db-1-vm")), held:))
      expect(rows(facts)).to eq([ [ "db-1", "Created again", "From /rails/storage/images/debian13-1.1.0.ova, 2 vCPU, 4 GB memory, 40 GB system disk, on the private network" ], [ "Address", "db-1-vm.example.net", "Points at 192.0.2.10" ] ])
      expect(effects(facts)).to eq([ "db-1 is down until it's done", "Kept: volume data, 100 GB" ])
      expect(facts).to include("complete" => true, "destroys" => false)
    end
  end

  describe "volumes" do
    let(:path) { "volumes/db-1/data.vmdk" }
    let(:file) { { "vsphere_virtual_disk.db-1_data" => volume_file(path, 20) } }

    def volume_change(kind, attached: true)
      files = attached ? [ { "write" => { "name" => "db-1" } } ] : [ { "volumes" => { "name" => "db-1", "volumes" => [] } } ]
      change(kind, name: "db-1", volume_path: (path if %w[volume_grow volume_delete].include?(kind)), files:)
    end

    def with_disks(*disks, **over) = old_vm("db-1").merge("disk" => [ vm_disk("disk0", 40), *disks ], **over.transform_keys(&:to_s))

    it "describes an Add, and the restart its first volume brings" do
      vm_after = with_disks(vm_volume(path, 1), enable_disk_uuid: true)
      facts = summary(volume_change("volume_add"), plan_of(planned("vsphere_virtual_disk.db-1_data", "create", after: volume_file(path, 50)),
                                                           planned(vm("db-1"), "update", before: old_vm("db-1"), after: vm_after, unknown: { "disk" => [ {}, { "uuid" => true, "size" => true } ] })))
      expect(rows(facts)).to eq([ [ "New volume", "data, 50 GB" ] ])
      expect(effects(facts)).to eq([ "db-1 restarts" ])
      expect(facts["complete"]).to be(true)
    end

    it "describes an Attach, and lists one it can't size, or a disk with settings of its own" do
      attach = ->(disk, held) { summary(volume_change("volume_attach"), plan_of(planned(vm("db-1"), "update", before: old_vm("db-1"), after: with_disks(disk, enable_disk_uuid: true)), held:)) }
      facts = attach.(vm_volume(path, 1), file)
      expect(rows(facts)).to eq([ [ "Volume data, 20 GB", "Unattached", "db-1" ] ])
      expect(facts["complete"]).to be(true)
      expect(attach.(vm_volume(path, 1), {})["complete"]).to be(false)
      expect(attach.(vm_volume(path, 1).merge("disk_sharing" => "sharingMultiWriter"), file)["complete"]).to be(false)
      expect(attach.(vm_volume(path, 1).merge("write_through" => true), file)["complete"]).to be(false)
      off = summary(volume_change("volume_attach"), plan_of(planned("vsphere_virtual_disk.db-1_data", "create", after: volume_file(path, 50)), planned(record_of("db-1"), "update", before: record("a"), after: record("a", content: "192.0.2.9")),
                                                            planned(vm("web-1"), "update", before: old_vm("web-1"), after: old_vm("web-1").merge("num_cpus" => 1)),
                                                            planned(vm("db-1"), "update", before: old_vm("db-1"), after: with_disks(vm_volume(path, 1)), sensitive: { "disk" => true })))
      expect(off["also"].size).to eq(3)
    end

    it "describes a Grow, naming the instance that restarts, or saying when one that is off does" do
      grow = planned("vsphere_virtual_disk.db-1_data", "update", before: volume_file(path, 20), after: volume_file(path, 40))
      at = ->(power) { { vm("db-1") => with_disks(vm_volume(path, 1, size: 20), power_state: power) } }
      facts = summary(volume_change("volume_grow"), plan_of(grow, held: at.("on")))
      expect(rows(facts)).to eq([ [ "Volume data on db-1", "20 GB", "40 GB" ] ])
      expect(facts).to include("complete" => true, "power_off" => [ "db-1" ])
      expect(effects(facts)).to eq([ "db-1 restarts" ])
      off = summary(volume_change("volume_grow"), plan_of(grow, held: at.("off")))
      expect(effects(off)).to eq([ "db-1 is off. If it's turned on before this, it restarts" ])
      expect(off["power_off"]).to eq([ "db-1" ]) # still confirmed, as before
      unattached = summary(volume_change("volume_grow", attached: false), plan_of(grow))
      expect(rows(unattached)).to eq([ [ "Volume data", "20 GB", "40 GB" ] ])
      other = planned("vsphere_virtual_disk.db-1_logs", "update", before: volume_file("volumes/db-1/logs.vmdk", 1), after: volume_file("volumes/db-1/logs.vmdk", 2))
      expect(summary(volume_change("volume_grow"), plan_of(grow, other, planned(record_of("db-1"), "update", before: record("a"), after: record("a", ttl: 5))))["also"].size).to eq(2)
    end

    it "says that approving a Grow whose disk grew already still grows the filesystem" do
      grown = volume_change("volume_grow").tap { _1.files = [ { "write" => { "name" => "db-1", "volumes" => [ { "path" => path, "size_gb" => 40 } ] } } ] }
      facts = summary(grown, plan_of)
      expect(effects(facts)).to eq([ "The disk is 40 GB already. Approving grows its filesystem." ])
      expect(facts).to include("nothing" => false, "complete" => true)
      loose = volume_change("volume_grow", attached: false).tap { _1.files = [ { "volumes" => { "name" => "db-1", "volumes" => [ { "path" => path, "size_gb" => 40 } ] } } ] }
      expect(effects(summary(loose, plan_of))).to eq([ "The disk is 40 GB already." ])
    end

    it "says that a Delete's disk is gone already" do
      facts = summary(volume_change("volume_delete", attached: false), plan_of)
      expect(effects(facts)).to eq([ "The disk was deleted already." ])
      expect(facts).to include("nothing" => false, "complete" => true)
    end

    it "describes a Delete with its detach, and lists a mixed one: another disk detached, or another volume deleted" do
      delete = planned("vsphere_virtual_disk.db-1_data", "delete", before: volume_file(path, 20))
      logs = vm_volume("volumes/db-1/logs.vmdk", 2)
      detach = ->(kept) { planned(vm("db-1"), "update", before: with_disks(vm_volume(path, 1), logs), after: with_disks(*kept)) }
      facts = summary(volume_change("volume_delete"), plan_of(delete, detach.([ logs ])))
      expect(rows(facts)).to eq([ [ "Volume data on db-1", "20 GB", "Deleted" ] ])
      expect(effects(facts)).to eq([ "Everything on this volume is erased, for good" ])
      expect(facts).to include("complete" => true, "destroys" => true)

      mixed = summary(volume_change("volume_delete"), plan_of(delete, detach.([]), planned("vsphere_virtual_disk.db-1_logs", "delete", before: volume_file("volumes/db-1/logs.vmdk", 10))))
      expect(mixed["complete"]).to be(false)
      expect(mixed["also"].map { [ _1["address"], _1["action"] ] }).to eq([ [ vm("db-1"), "updated in place" ], [ "vsphere_virtual_disk.db-1_logs", "deleted" ] ])
      expect(summary(volume_change("volume_delete", attached: false), plan_of(delete, detach.([ logs ])))["also"].size).to eq(1)
      resized = planned(vm("db-1"), "update", before: with_disks(vm_volume(path, 1)), after: with_disks, sensitive: { "disk" => true })
      expect(summary(volume_change("volume_delete"), plan_of(delete, resized))["also"].size).to eq(1)
    end

    it "takes a size left out for a volume only while its own resource's stays as it was" do
      left_out = planned(vm("db-1"), "update", before: with_disks(vm_volume(path, 1, size: 20)), after: with_disks(vm_volume(path, 1)).merge("num_cpus" => 4))
      resize = change("resize", name: "db-1")
      expect(summary(resize, plan_of(left_out, held: file))["complete"]).to be(true)
      facts = summary(resize, plan_of(left_out, planned("vsphere_virtual_disk.db-1_data", "update", before: volume_file(path, 20), after: volume_file(path, 40))))
      expect(facts["also"].map { _1["address"] }).to eq([ vm("db-1"), "vsphere_virtual_disk.db-1_data" ])
      expect(facts["also"].first["changes"]).to include("name" => "disk[#{path}].size", "was" => "20", "value" => "none")
    end

    it "takes a volume's size on its instance as the volume's own" do
      grown = planned(vm("db-1"), "update", before: with_disks(vm_volume(path, 1, size: 10)), after: with_disks(vm_volume(path, 1, size: 20)).merge("num_cpus" => 4))
      expect(summary(change("resize", name: "db-1"), plan_of(grown, held: file))["complete"]).to be(true)
    end
  end

  describe "firewall rules" do
    let(:access) { change("access", name: "tenant_shop", root: "network", path: "tf-config/projects/network/access_tenant_shop.tf", files: [ { "tenant_access" => { "tenant" => "shop" } } ]) }
    let(:variables) { { "wan_interface" => "wan", "network_interfaces" => { "protected" => "lan" }, "tenants" => { "lab" => { "interface" => "opt5" } } } }
    let(:aliases) do
      { 'module.access_tenant_shop.opnsense_firewall_alias.hosts["web-1"]' => firewall_alias("opw_web", "web-1-vm.example.net"),
        'module.access_tenant_shop.opnsense_firewall_alias.ports["web-1/https"]' => firewall_alias("opw_https", %w[443 8443], type: "port"),
        'module.tenant["lab"].opnsense_firewall_alias.net[0]' => firewall_alias("opw_lab", "198.51.100.0/28", type: "network"),
        "module.access_db-1.opnsense_firewall_alias.host" => firewall_alias("opw_db", "db-1-vm.example.net"),
        'module.access_tenant_shop.opnsense_firewall_alias.sources["t9"]' => firewall_alias("opw_src", "lb.example.net") }
    end

    def rule(id, actions, **) = planned(%(module.access_tenant_shop.opnsense_firewall_filter.targets["#{id}"]), actions, unknown: Array(actions) == [ "create" ] ? { "id" => true } : {}, **)

    def describe_rules(*changes) = summary(access, plan_of(*changes, held: aliases, variables:))

    it "says who reaches what, from what each rule holds" do
      forward = planned('module.access_tenant_shop.opnsense_firewall_nat_port_forward.internet["t3"]', "create", after: port_forward(port: "443", target: "opw_web", target_port: "443"))
      facts = describe_rules(rule("t1", "create", after: firewall_rule(source: "opw_lab", to: "opw_web", port: "opw_https", description: "opw says something else")),
                             rule("t2", "create", after: firewall_rule(on: "wan", to: "opw_web", port: "443")), forward,
                             rule("t4", "create", after: firewall_rule(source: "opw_src", on: "lan", to: "Stripe", port: "443", protocol: "TCP/UDP")),
                             rule("t5", "create", after: firewall_rule(source: "lan", on: "lan", to: "opw_db", protocol: "any")),
                             rule("t6", "create", after: firewall_rule(source: "opt9", on: %w[opt5 opt9], action: "block")))
      expect(rows(facts)).to eq([
        [ "New rule", "tenant lab (198.51.100.0/28) → web-1 (web-1-vm.example.net)", "TCP 443, 8443" ], [ "New rule", "the internet → web-1 (web-1-vm.example.net)", "TCP 443" ],
        [ "New rule", "the internet, port 443 → web-1 (web-1-vm.example.net), port 443", "TCP" ], [ "New rule", "lb.example.net → Stripe, arriving from the protected network", "TCP/UDP 443" ],
        [ "New rule", "the protected network → db-1 (db-1-vm.example.net)", "Everything" ], [ "New block", "Block opt9 → anywhere, arriving from tenant lab and opt9", "TCP any port" ]
      ])
      expect(facts["complete"]).to be(true)
      expect(rows(describe_rules(rule("t7", "create", after: firewall_rule(on: "opt5")))).first[1]).to eq("anything from tenant lab → anywhere")
    end

    # VPN-NETWORK.
    it "says plainly what the VPN can reach, and lists a rule from it that isn't quite that" do
      variables["network_interfaces"]["vpn"] = "opt20"
      from_vpn = ->(**said) { firewall_rule(source: "opt20", on: "opt20", to: "opw_web", port: "443", **said).tap { _1["source_routing"]["disable_reply_to"] = true } }
      facts = describe_rules(rule("t1", "create", after: from_vpn.()), rule("t2", "create", after: from_vpn.(port: "opw_https", protocol: "UDP")), rule("t3", "delete", before: from_vpn.()), rule("t4", "update", before: from_vpn.(), after: from_vpn.(port: "80")))
      expect(rows(facts)).to eq([ [ "New rule", "VPN can reach web-1 on 443", "web-1-vm.example.net, TCP" ], [ "New rule", "VPN can reach web-1 on 443, 8443", "web-1-vm.example.net, UDP" ], [ "Rule removed", "VPN can reach web-1 on 443", "web-1-vm.example.net, TCP" ],
                                  [ "Rule changed", "VPN can reach web-1 on 443, web-1-vm.example.net, TCP", "VPN can reach web-1 on 80, web-1-vm.example.net, TCP" ] ])
      expect(facts["complete"]).to be(true)
      made = { hosts: [ 'hosts["web-1"]', aliases.values.first ], ports: [ 'ports["web-1/https"]', firewall_alias("opw_https", %w[443], type: "port") ] }.values.map { |name, values| planned("module.access_tenant_shop.opnsense_firewall_alias.#{name}", "create", after: values, unknown: { "id" => true }) }
      expect(summary(access, plan_of(*made, rule("t1", "create", after: from_vpn.(port: "opw_https")), variables:))).to include("complete" => true, "also" => []) # with the aliases that the first rule makes
      { from_vpn.(on: %w[opt20 lan]) => "VPN → web-1 (web-1-vm.example.net), arriving from VPN and the protected network", from_vpn.(on: "opt5") => "VPN → web-1 (web-1-vm.example.net), arriving from tenant lab",
        from_vpn.(to: "Stripe") => "VPN → Stripe", from_vpn.(action: "block") => "Block VPN → web-1 (web-1-vm.example.net)", from_vpn.().tap { _1["filter"]["destination"]["invert"] = true } => "VPN → anywhere but web-1 (web-1-vm.example.net)" }
        .each { |odd, words| expect(rows(describe_rules(rule("t1", "create", after: odd))).first.second).to eq(words) }
      # Its answers go by its gateway: listed, as is a rule for anyone else that has them not to.
      [ from_vpn.().tap { _1["source_routing"]["disable_reply_to"] = false }, firewall_rule(source: "opw_lab", to: "opw_web", port: "443").tap { _1["source_routing"]["disable_reply_to"] = true } ].each do |odd|
        expect(describe_rules(rule("t1", "create", after: odd))["complete"]).to be(false)
      end
    end

    it "calls no other network the VPN, whatever the settings say" do
      said = lambda do |on, **settings|
        made = firewall_rule(source: on, on:, to: "opw_web", port: "443").tap { _1["source_routing"]["disable_reply_to"] = true }
        facts = summary(access, plan_of(rule("t1", "create", after: made), held: aliases, variables: variables.deep_merge("network_interfaces" => { "vpn" => on }, **settings)))
        [ rows(facts).first.second, facts["complete"] ]
      end
      expect(said.("opt20")).to eq([ "VPN can reach web-1 on 443", true ])
      expect(said.("opt5")).to eq([ "tenant lab → web-1 (web-1-vm.example.net)", false ]) # by the plan's own tenants
      expect(said.("opt3", "wan_interface" => "opt3")).to eq([ "the internet → web-1 (web-1-vm.example.net)", false ])
      expect(said.("opt4", "network_interfaces" => { "vpn" => "opt4", "public" => "opt4" })).to eq([ "the public network → web-1 (web-1-vm.example.net)", false ])
      new_tenant!("payments", interface_identifier: "opt20") # and by the console's
      expect(said.("opt20")).to eq([ "tenant payments → web-1 (web-1-vm.example.net)", false ])
    end

    it "says what a removed, changed or renamed rule did, and lists one that isn't how the console makes them" do
      old = firewall_rule(source: "opw_lab", to: "opw_web", port: "443")
      facts = describe_rules(rule("t1", "delete", before: old), rule("t2", "update", before: old, after: firewall_rule(source: "opw_lab", to: "opw_web", port: "80")),
                             rule("t3", "update", before: old, after: old.merge("description" => "opw new")), rule("t4", "delete", before: firewall_rule(action: "block")))
      expect(rows(facts)).to eq([
        [ "Rule removed", "tenant lab (198.51.100.0/28) → web-1 (web-1-vm.example.net)", "TCP 443" ],
        [ "Rule changed", "tenant lab (198.51.100.0/28) → web-1 (web-1-vm.example.net), TCP 443", "tenant lab (198.51.100.0/28) → web-1 (web-1-vm.example.net), TCP 80" ],
        [ "Rule renamed", "opw rule", "opw new", "tenant lab (198.51.100.0/28) → web-1 (web-1-vm.example.net), TCP 443" ], [ "Rule removed", "Block anything from tenant lab → anywhere", "TCP any port" ]
      ])
      expect(effects(facts)).to eq([ "What a removed rule allowed stops working" ])
      [ firewall_rule.tap { _1["filter"]["direction"] = "any" }, firewall_rule.tap { _1["filter"]["quick"] = false }, firewall_rule(action: "reject"), firewall_rule(enabled: false),
        firewall_rule.tap { _1["filter"]["source"]["invert"] = true }, firewall_rule.tap { _1["stateful_firewall"]["max"]["states"] = 5 } ].each do |odd|
        expect(describe_rules(rule("t1", "create", after: odd))["complete"]).to be(false)
      end
      expect(describe_rules(rule("t1", "update", before: old, after: old.merge("sequence" => 5)))["complete"]).to be(false)
      expect(describe_rules(rule("t1", %w[delete create], before: old, after: old))["complete"]).to be(false)
      expect(describe_rules(planned("module.tenant[\"lab\"].opnsense_firewall_filter.dns[0]", "delete", before: old))["complete"]).to be(false)
      expect(describe_rules(planned("module.access_tenant_shop.opnsense_kea_subnet.x", "delete", before: {}))["complete"]).to be(false)
    end

    it "says the network a rule arrives on when its source doesn't, so moving it to the WAN never reads the same" do
      lan, wan = %w[opt5 wan].map { firewall_rule(source: "opw_lab", to: "opw_web", port: "443", on: _1) }
      facts = describe_rules(rule("t1", "update", before: lan, after: wan))
      expect(rows(facts)).to eq([ [ "Rule changed", "tenant lab (198.51.100.0/28) → web-1 (web-1-vm.example.net), TCP 443", "tenant lab (198.51.100.0/28) → web-1 (web-1-vm.example.net), arriving from the internet, TCP 443" ] ])
      expect(facts["complete"]).to be(true)
      blocked = describe_rules(rule("t1", "update", before: lan, after: lan.deep_merge("filter" => { "action" => "block" })))
      expect(effects(blocked)).to eq([ "What a removed rule allowed stops working" ])
      expect(rows(blocked).sole.last).to start_with("Block tenant lab")
    end

    it "says a port forward's own address when it isn't the WAN's, and lists a rule in an unusual place or with the same words" do
      to = ->(net) { port_forward(port: "443", target: "opw_web", target_port: "443").deep_merge("destination" => { "net" => net }) }
      address = 'module.access_tenant_shop.opnsense_firewall_nat_port_forward.internet["t3"]'
      facts = describe_rules(planned(address, "update", before: to.("wanip"), after: to.("203.0.113.9")))
      expect(rows(facts)).to eq([ [ "Rule changed", "the internet, port 443 → web-1 (web-1-vm.example.net), port 443, TCP", "the internet, to 203.0.113.9, port 443 → web-1 (web-1-vm.example.net), port 443, TCP" ] ])
      expect(facts["complete"]).to be(true)
      expect(describe_rules(rule("t1", "create", after: firewall_rule(source: "opw_lab", sequence: 1)))["also"].sole["changes"]).to include("name" => "sequence", "value" => "1")
      # Two aliases with the same address read the same: nothing says what changes, so it is listed.
      twin = { 'module.access_tenant_shop.opnsense_firewall_alias.sources["t8"]' => firewall_alias("opw_twin", "lb.example.net") }
      same = summary(access, plan_of(rule("t1", "update", before: firewall_rule(source: "opw_src"), after: firewall_rule(source: "opw_twin")), held: aliases.merge(twin), variables:))
      expect(same).to include("rows" => [], "complete" => false)
    end

    it "says a destination turned round, and lists one that is turned round from anywhere" do
      to = ->(net, invert) { firewall_rule(source: "opw_lab", to: net, port: "123").tap { _1["filter"]["destination"]["invert"] = invert } }
      facts = describe_rules(rule("t1", "update", before: to.("any", false), after: to.("opw_web", true)), rule("t2", "update", before: to.("opw_web", true), after: to.("opw_web", false)))
      web, but = "tenant lab (198.51.100.0/28) → web-1 (web-1-vm.example.net), TCP 123", "tenant lab (198.51.100.0/28) → anywhere but web-1 (web-1-vm.example.net), TCP 123"
      expect(rows(facts)).to eq([ [ "Rule changed", "tenant lab (198.51.100.0/28) → anywhere, TCP 123", but ], [ "Rule changed", but, web ] ])
      expect(facts["complete"]).to be(true)
      expect(describe_rules(rule("t1", "create", after: to.("any", true)))["also"].sole["changes"]).to include("name" => "filter.destination.invert", "value" => "true")
    end

    it "lists another tenant's rule as from outside the request, and describes an old file's that it deletes" do
      theirs = 'module.access_tenant_lab.opnsense_firewall_filter.targets["t1"]'
      facts = describe_rules(planned(theirs, "create", after: firewall_rule(source: "opw_lab", to: "opw_web", port: "22")), rule("t2", "create", after: firewall_rule(source: "opw_lab", to: "opw_web", port: "443")))
      expect(rows(facts).size).to eq(1)
      expect(facts["also"].sole).to include("address" => theirs, "action" => "created")
      expect(facts["also"].sole).not_to have_key("own")
      access.files = [ *access.files, { "delete" => "tf-config/projects/network/access_db-1.tf" } ]
      old = planned('module.access_db-1.opnsense_firewall_filter.tenant_grants["g1"]', "delete", before: firewall_rule(source: "opw_lab", to: "opw_db", port: "5432"))
      expect(describe_rules(old)).to include("complete" => true, "also" => [])
    end

    it "lists a setting that reads the same before and after, though the rule's row says it for something else that changes" do
      twin = { 'module.access_tenant_shop.opnsense_firewall_alias.sources["t8"]' => firewall_alias("opw_twin", "lb.example.net") }
      facts = summary(access, plan_of(rule("t1", "update", before: firewall_rule(source: "opw_src", port: "80"), after: firewall_rule(source: "opw_twin", port: "443")), held: aliases.merge(twin), variables:))
      expect(rows(facts).sole.drop(1)).to match([ start_with("lb.example.net").and(end_with("TCP 80")), start_with("lb.example.net").and(end_with("TCP 443")) ])
      expect(facts["complete"]).to be(false)
      expect(facts["also"].sole["changes"]).to include("name" => "filter.source.net", "was" => "opw_src", "value" => "opw_twin")
    end

    it "reads a removed rule's aliases as they were, with the rule" do
      host = 'module.access_tenant_shop.opnsense_firewall_alias.hosts["db-1"]'
      facts = describe_rules(planned(host, "delete", before: firewall_alias("opw_db1", "db-1-vm.example.net")), rule("t1", "delete", before: firewall_rule(source: "opw_lab", to: "opw_db1", port: "5432")))
      expect(rows(facts)).to eq([ [ "Rule removed", "tenant lab (198.51.100.0/28) → db-1 (db-1-vm.example.net)", "TCP 5432" ] ])
      moved = describe_rules(planned(host, "update", before: firewall_alias("opw_db1", "a.example.net"), after: firewall_alias("opw_db1", "b.example.net")), rule("t1", "delete", before: firewall_rule(source: "opw_lab", to: "opw_db1", port: "5432")))
      expect(rows(moved).last[1]).to eq("tenant lab (198.51.100.0/28) → db-1 (a.example.net)")
    end

    it "reads an alias through the rules that use it, and gives one that changes what other rules let in a row" do
      host = 'module.access_tenant_shop.opnsense_firewall_alias.hosts["db-1"]'
      port = 'module.access_tenant_shop.opnsense_firewall_alias.ports["db-1/pg"]'
      facts = describe_rules(planned(host, "create", after: firewall_alias("opw_new", "db-1-vm.example.net")), planned(port, "create", after: firewall_alias("opw_pg", "5432", type: "port")),
                             rule("t1", "create", after: firewall_rule(source: "opw_lab", to: "opw_new", port: "opw_pg")))
      expect(rows(facts)).to eq([ [ "New rule", "tenant lab (198.51.100.0/28) → db-1 (db-1-vm.example.net)", "TCP 5432" ] ])
      alone = describe_rules(planned(port, "create", after: firewall_alias("opw_pg", "5432", type: "port")), planned(host, "delete", before: firewall_alias("opw_new", "db-1-vm.example.net")),
                             planned('module.access_tenant_shop.opnsense_firewall_alias.hosts["web-1"]', "update", before: firewall_alias("opw_web", "a.example.net"), after: firewall_alias("opw_web", "b.example.net")),
                             planned('module.access_tenant_shop.opnsense_firewall_alias.sources["x"]', "update", before: firewall_alias("opw_s", "a", description: "opw 1"), after: firewall_alias("opw_s", "a", description: "opw 2")),
                             planned('module.access_tenant_shop.opnsense_firewall_alias.sources["y"]', "create", after: firewall_alias("opw_y", [])))
      expect(rows(alone)).to eq([ [ "Port pg on db-1 added", "5432" ], [ "db-1's address removed", "db-1-vm.example.net" ], [ "web-1's address changes", "a.example.net", "b.example.net" ], [ "opw_y added", "none" ] ])
      expect(alone["complete"]).to be(true)
      odd = describe_rules(planned(host, "update", before: firewall_alias("a", "x"), after: firewall_alias("b", "x")), planned(port, "create", after: firewall_alias("c", "1", enabled: false)),
                           planned(host, %w[delete create], before: firewall_alias("a", "x"), after: firewall_alias("a", "x")))
      expect(odd["also"].size).to eq(3)
    end

    it "says a migration's rules stay the same, and lists one that changes more than a description" do
      migrate = change("access_migrate", name: "tenant_shop", root: "network", files: [ { "tenant_access" => { "tenant" => "shop" } } ])
      same = rule("t1", "update", before: firewall_rule, after: firewall_rule(description: "opw new"))
      expect(summary(migrate, plan_of(same))).to include("complete" => true, "rows" => [ { "label" => "Rules", "value" => "Stay the same", "note" => "They move into one place" } ])
      expect(summary(migrate, plan_of(rule("t1", "update", before: firewall_rule, after: firewall_rule(port: "22"))))["complete"]).to be(false)
    end
  end

  describe "tenants" do
    before { new_tenant!("shop", posture: "protected", interface_identifier: "opt7", root_written: true) }

    let(:entry) { { "posture" => "protected", "subnet" => "198.51.100.0/28", "interface" => "opt7" } }

    def tenant_change(step) = change("tenant", name: "tenants", root: "network", path: "tf-config/generated/tenants.tfvars", files: [ step == "root" ? { "tenant_root" => { "tenant" => "shop" } } : { "tenants" => { "tenant" => "shop", "step" => step, "entries" => [] } } ])

    def combined(**plans) = Runs::CombinedPlan.new(plans.transform_keys(&:to_s))

    let(:vlan) { { "tag" => 2702, "parent" => "igb1", "description" => "opw t_shop", "priority" => 0, "device" => "" } }
    let(:group) { { "name" => "t_shop", "vlan_id" => 2702, "virtual_switch_name" => "vSwitch0", "host_system_id" => "host", "allow_promiscuous" => false, "active_nics" => nil } }
    let(:kea) { { "subnet" => "198.51.100.0/28", "pools" => [ "198.51.100.2-198.51.100.14" ], "routers" => [ "198.51.100.1" ], "dns_servers" => [ "198.51.100.1" ], "ntp_servers" => [ "198.51.100.1" ], "match_client_id" => false, "auto_collect" => false,
                    "domain_name" => "", "description" => "opw" } }
    let(:net) { firewall_alias("opw_t_shop", "198.51.100.0/28", type: "network") }

    it "describes its creation: its name, posture and range from the plan's own settings, and its network" do
      facts = summary(tenant_change("create"), combined(shop: plan_of, host: plan_of(planned('vsphere_host_port_group.tenant["shop"]', "create", after: group, unknown: { "key" => true, "computed_policy" => true }), outputs: { "port_groups" => { "actions" => [ "update" ] } }),
                                                        network: plan_of(planned('module.tenant["shop"].opnsense_interfaces_vlan.this', "create", after: vlan, unknown: { "id" => true }), variables: { "tenants" => { "shop" => entry } })))
      expect(rows(facts)).to eq([ [ "Name", "shop" ], [ "Posture", "Protected" ], [ "Address range", "198.51.100.0/28" ], [ "Port group", "t_shop", "VLAN 2702 on vSwitch0" ], [ "Network", "VLAN 2702", "On igb1" ] ])
      expect(facts).to include("complete" => true, "destroys" => false)
    end

    it "lists a port group that lets a guest listen in, another tenant's objects and an output that isn't the port groups" do
      facts = summary(tenant_change("create"), combined(host: plan_of(planned('vsphere_host_port_group.tenant["shop"]', "create", after: group.merge("allow_promiscuous" => true)), planned('vsphere_host_port_group.tenant["lab"]', "update", before: group, after: group),
                                                                      outputs: { "other" => { "actions" => [ "create" ] } }),
                                                        network: plan_of(planned('module.tenant["shop"].opnsense_interfaces_vlan.this', "update", before: vlan, after: vlan.merge("tag" => 9)), planned('module.tenant["shop"].odd_thing.x', "create", after: {}))))
      expect(facts["also"].size).to eq(5)
      expect(facts["also"].first["changes"]).to include("name" => "allow_promiscuous", "value" => "true")
      expect(facts["also"].first["root"]).to eq("host")
    end

    it "describes its second step: the range it gives out and its starting rules, and their removal" do
      objects = ->(actions) do
        side = actions == "create" ? :after : :before
        [ planned('module.tenant["shop"].opnsense_kea_subnet.this[0]', actions, side => kea), planned('module.tenant["shop"].opnsense_firewall_alias.net[0]', actions, side => net),
          planned('module.tenant["shop"].opnsense_firewall_filter.dns[0]', actions, side => firewall_rule(source: "opw_t_shop", to: "198.51.100.1", port: "53", protocol: "TCP/UDP", on: "opt7", sequence: 4100)),
          planned('module.tenant["shop"].opnsense_firewall_filter.last[0]', actions, side => firewall_rule(source: "opw_t_shop", protocol: "any", on: "opt7", action: "block", sequence: 9000)) ]
      end
      facts = summary(tenant_change("assign"), plan_of(*objects.("create")))
      expect(rows(facts)).to eq([ [ "Address range", "198.51.100.0/28", "Gives out 198.51.100.2-198.51.100.14, gateway, DNS and time server 198.51.100.1" ],
                                  [ "Starting rules", "2 rules", "tenant shop (198.51.100.0/28) → 198.51.100.1, TCP/UDP 53", "Block tenant shop (198.51.100.0/28) → anywhere, Everything" ] ])
      expect(facts["complete"]).to be(true)
      dropped = summary(tenant_change("drop"), plan_of(*objects.("delete")))
      expect(rows(dropped).map(&:first)).to eq([ "Address range", "Rules removed" ])
      expect(effects(dropped)).to include("shop's network stops working")
      expect(dropped).to include("complete" => true, "destroys" => true)
      expect(summary(tenant_change("assign"), plan_of(planned('module.tenant["shop"].opnsense_kea_subnet.this[0]', "create", after: kea.merge("next_server" => "x"))))["complete"]).to be(false)
    end

    # RAILS-WALL (ADR 0026 section 4).
    it "says that a new tenant never reaches the private networks, and where time leads and doesn't" do
      own = { 'module.tenant["shop"].opnsense_firewall_alias.net[0]' => net, "opnsense_firewall_alias.private_networks" => firewall_alias("opw_private_networks", %w[203.0.113.0/25 203.0.113.128/26], type: "network"),
              "opnsense_firewall_alias.tenant_networks" => firewall_alias("opw_tenant_networks", %w[198.51.100.0/24 203.0.113.0/24], type: "network") }
      rules = { "wall[0]" => { to: "opw_private_networks", protocol: "any", action: "block", sequence: 4105 }, 'time_gateway["ntp"]' => { to: "198.51.100.1", port: "123", protocol: "UDP", sequence: 4108 },
                'time["ntp"]' => { to: "opw_tenant_networks", port: "123", protocol: "UDP", sequence: 4110 } }
      made = rules.map { |name, rule| planned(%(module.tenant["shop"].opnsense_firewall_filter.#{name}), "create", after: firewall_rule(source: "opw_t_shop", on: "opt7", **rule).tap { _1["filter"]["destination"]["invert"] = name.start_with?("time[") }) }
      facts = summary(tenant_change("assign"), plan_of(*made, held: own))
      expect(rows(facts).sole.drop(2)).to eq([ "Block tenant shop (198.51.100.0/28) → the private networks (203.0.113.0/25, 203.0.113.128/26), Everything", "tenant shop (198.51.100.0/28) → 198.51.100.1, UDP 123",
                                               "tenant shop (198.51.100.0/28) → anywhere but the tenants' networks (198.51.100.0/24, 203.0.113.0/24), UDP 123" ])
      expect(facts).to include("complete" => true, "also" => [])
    end

    it "says each address a network tells its instances to use, and lists a switch the console has the other way" do
      subnet = ->(**over) { summary(tenant_change("assign"), plan_of(planned('module.tenant["shop"].opnsense_kea_subnet.this[0]', "create", after: kea.merge(over.transform_keys(&:to_s))))) }
      expect(rows(subnet.(dns_servers: [ "198.51.100.9" ], ntp_servers: []))).to eq([ [ "Address range", "198.51.100.0/28", "Gives out 198.51.100.2-198.51.100.14, gateway 198.51.100.1, DNS 198.51.100.9, no time server" ] ])
      expect(rows(subnet.(routers: [], dns_servers: nil)).sole.last).to end_with(".14, no gateway, no DNS, time server 198.51.100.1")
      %w[auto_collect match_client_id].each do |switch|
        facts = subnet.(switch => true)
        expect(facts["complete"]).to be(false)
        expect(facts["also"].sole["changes"]).to include("name" => switch, "value" => "true")
      end
    end

    it "describes a rail of the tenant's as the tenant's own (ADR 0026)" do
      facts = summary(tenant_change("create"), combined(host: plan_of(planned('vsphere_host_port_group.tenant["shop/private"]', "create", after: group.merge("name" => "t_shop_private"))),
                                                        network: plan_of(planned('module.tenant["shop/private"].opnsense_interfaces_vlan.this', "create", after: vlan), variables: { "tenants" => { "lab/public" => { "subnet" => "x" }, "shop/private" => entry } })))
      expect(rows(facts)).to eq([ [ "Name", "shop" ], [ "Posture", "Protected" ], [ "Address range", "198.51.100.0/28" ], [ "Port group", "t_shop_private", "VLAN 2702 on vSwitch0" ], [ "Network", "VLAN 2702", "On igb1" ] ])
      expect(facts["complete"]).to be(true)
      expect(summary(tenant_change("create"), combined(host: plan_of(planned('vsphere_host_port_group.tenant["shop-2/private"]', "create", after: group))))["complete"]).to be(false)
    end

    it "lists what a new tenant's plan puts back on another tenant's network as from outside the request" do
      theirs = planned('module.tenant["lab"].opnsense_kea_subnet.this[0]', "update", before: kea.merge("domain_name" => "example.net", "auto_collect" => true, "match_client_id" => true), after: kea)
      facts = summary(tenant_change("assign"), plan_of(planned('module.tenant["shop"].opnsense_kea_subnet.this[0]', "create", after: kea), theirs))
      expect(facts["also"].sole).to eq("address" => 'module.tenant["lab"].opnsense_kea_subnet.this[0]', "root" => "network", "action" => "updated in place",
                                       "changes" => [ { "name" => "match_client_id", "was" => "true", "value" => "false" }, { "name" => "auto_collect", "was" => "true", "value" => "false" }, { "name" => "domain_name", "was" => "example.net", "value" => "none" } ])
    end

    it "describes writing its root, its removal, and an emptied legacy tenant's" do
      expect(effects(summary(tenant_change("root"), plan_of))).to eq([ "Nothing changes on the network" ])
      facts = summary(tenant_change("remove"), combined(network: plan_of(planned('module.tenant["shop"].opnsense_interfaces_vlan.this', "delete", before: vlan)), host: plan_of(planned('vsphere_host_port_group.tenant["shop"]', "delete", before: group))))
      expect(rows(facts)).to eq([ [ "Tenant", "shop", "Deleted" ] ])
      expect(effects(facts)).to eq([ "Its address range is free again" ])
      expect(facts["complete"]).to be(true)
      facts = summary(change("tenant_root", root: "legacy/fleet", files: [ { "tenant_root" => { "tenant" => "legacy/fleet", "step" => "delete" } } ]), plan_of)
      expect(rows(facts)).to eq([ [ "Tenant", "fleet (Legacy)", "Deleted" ] ])
      expect(effects(facts)).to eq([ "It holds nothing" ])
    end
  end

  describe "a move" do
    before { new_tenant!("ci", posture: "protected", interface_identifier: "opt9", root_written: true) }

    let(:move) { change("move", name: "sandbox", root: "ci", source_root: "legacy/fleet") }
    let(:range) { Tenant.find_by!(key: "ci").cidr }

    def plans(target:, network: move_network_plan) = Runs::CombinedPlan.new("ci" => target, "legacy/fleet" => move_source_plan, "network" => network)
    # MovePlans' documents, as plans.
    def of(document) = Runs::TerraformPlan.new(document)

    it "says where it goes, that its address changes and it restarts, and which outbound rules move or go" do
      target = of(move_target_plan)
      network = of(move_network_plan(moved: [], extra: [
        planned('module.access_sandbox.opnsense_firewall_filter.egress["e1"]', "update", before: firewall_rule(to: "Stripe", port: "443", on: "opt2"), after: firewall_rule(to: "Stripe", port: "443", on: "opt9")),
        planned('module.access_sandbox.opnsense_firewall_filter.egress["e2"]', "delete", before: firewall_rule(source: "10.28.0.22", to: "Debian", port: "80", on: "opt2")) ]))
      facts = summary(move, Runs::CombinedPlan.new("ci" => target, "legacy/fleet" => of(move_source_plan), "network" => network))
      expect(rows(facts)).to eq([ [ "Tenant", "fleet (Legacy)", "ci" ], [ "sandbox's network", "the public network", "tenant ci's network" ], [ "IP address", "10.28.0.22", "a new one in #{range}" ], [ "DNS name", "sandbox-vm", "Points to its new address once it has moved" ],
                                  [ "Outbound rule moves", "anything from opt2 → Stripe, TCP 443", "anything from tenant ci → Stripe, TCP 443" ],
                                  [ "Outbound rule goes", "10.28.0.22 → Debian, arriving from opt2", "TCP 80, ci has it already" ] ])
      expect(effects(facts)).to eq([ "sandbox restarts" ])
      expect(facts).to include("complete" => true, "destroys" => true)
    end

    # The shape of a real move's plan (change #53, 2026-12-22): the import reads back none of content, value and
    # allow_overwrite, so nothing in the plan says what the record had.
    describe "its record" do
      let(:security) { change("move", name: "security", root: "ci", source_root: "legacy/fleet") }
      let(:address) { "module.security.cloudflare_record.this[0]" }

      # had: the address in the target's state, for a record imported already. vm: whether the plan imports the instance.
      def moved(content: "10.28.0.53", overwrite: false, had: nil, import: true, vm: true, ip: "10.28.0.53", more: {}, **over)
        before = record("security-vm", content: had, allow_overwrite: nil)
        guest = old_vm("security", ip:, **over)
        instance = planned("module.security.vsphere_virtual_machine.this", "no-op", before: guest, after: guest, importing: { "id" => "/dc-01/vm/security" })
        set = planned(address, "update", before:, after: before.merge("content" => content, "allow_overwrite" => overwrite).merge(more), importing: ({ "id" => MovePlans::RECORD_ID } if import))
        summary(security, Runs::CombinedPlan.new("ci" => plan_of(*[ (instance if vm), set ].compact, held: vm ? {} : { "module.security.vsphere_virtual_machine.this" => guest })))
      end

      def dns(facts) = rows(facts).select { _1.first.match?(/DNS|security-vm/) }

      it "says where it ends: at the new address, whatever it had before" do
        facts = moved
        expect(dns(facts)).to eq([ [ "DNS name", "security-vm.example.net", "Points to its new address once it has moved" ] ])
        expect(facts).to include("complete" => true, "also" => [])
        docker = moved(ip: "172.18.0.1", guest_ip_addresses: [ "172.18.0.1", "10.28.0.53" ])
        expect(docker).to include("complete" => true, "rows" => facts["rows"].map { _1["label"] == "IP address" ? anything : _1 })
      end

      it "says the same for a resumed move, whose record is imported already, with its address read back or not" do
        [ nil, "10.28.0.40" ].each do |had|
          facts = moved(import: false, vm: false, had:)
          expect(dns(facts)).to eq([ [ "DNS name", "security-vm.example.net", "Points to its new address once it has moved" ] ])
          expect(facts).to include("complete" => true, "also" => [])
        end
      end

      it "gives the address of an instance that keeps it" do
        address = Tenant.find_by!(key: "ci").pool_range.first.to_s
        expect(dns(moved(content: address, ip: address))).to eq([ [ "DNS name", "security-vm.example.net", "Points to #{address}" ] ])
      end

      it "is listed, with no row, when it isn't set to the instance's own address, or another setting changes" do
        other = moved(content: "10.28.0.99")
        expect(dns(other)).to be_empty
        expect(other["also"].sole).to include("address" => address, "action" => "imported, updated in place", "own" => true)
        expect(other["also"].sole["changes"]).to include("name" => "content", "was" => "none", "value" => "10.28.0.99")
        expect(moved(content: "10.28.0.99", import: false, had: "10.28.0.53")["also"].sole["changes"]).to include("name" => "content", "was" => "10.28.0.53", "value" => "10.28.0.99")
        { { overwrite: true } => { "name" => "allow_overwrite", "was" => "none", "value" => "true" }, { more: { "ttl" => 60 } } => { "name" => "ttl", "was" => "300", "value" => "60" } }.each do |setting, listed|
          facts = moved(**setting)
          expect(dns(facts)).to be_empty
          expect(facts["also"].sole["changes"]).to include(listed)
        end
      end
    end

    it "says the address stays when it is in the target's range, and lists what a move never does" do
      address = Tenant.find_by!(key: "ci").pool_range.first.to_s
      stays = move_target_plan(card: false)
      stays["resource_changes"].first["change"]["before"]["default_ip_address"] = address
      stays["resource_changes"].second["change"]["after"]["content"] = address
      facts = summary(move, Runs::CombinedPlan.new("ci" => of(stays), "legacy/fleet" => of(move_source_plan)))
      expect(rows(facts)).to eq([ [ "Tenant", "fleet (Legacy)", "ci" ], [ "IP address", address, "Stays the same" ], [ "DNS name", "sandbox-vm", "Points to #{address}" ] ])
      expect(facts).to include("complete" => true, "effects" => [])
      odd = summary(move, Runs::CombinedPlan.new("ci" => of(move_target_plan(extra: [ planned(vm("web-1"), "create", after: new_vm("web-1")), planned(vm("web-2"), "update", before: old_vm("web-2"), after: old_vm("web-2")) ])),
                                                 "legacy/fleet" => of(move_source_plan(extra: [ planned(vm("web-1"), "delete", before: old_vm("web-1")) ])),
                                                 "network" => of(move_network_plan(moved: [], extra: [ planned("opnsense_firewall_alias.x", "create", after: {}), planned('module.access_sandbox.opnsense_firewall_filter.egress["e3"]', "forget", before: {}),
                                                                                                       planned('module.access_sandbox.opnsense_firewall_filter.egress["e4"]', "create", after: firewall_rule(enabled: false)) ]))))
      expect(odd["also"].size).to eq(6)
    end
  end

  describe "Cloudflare Access" do
    let(:file) { { "access_control" => { "tenant" => "ci", "name" => "web-1", "hostnames" => [ { "hostname" => "app.example.net", "allow" => "office", "session" => "24h", "bypass" => [] } ] } } }
    let(:protect) { change("access_control", root: "ci", files: [ file ], path: "tf-config/tenants/ci/access_control_web-1.tf") }

    before { new_tenant!("ci", posture: "protected", interface_identifier: "opt9", root_written: true) }

    def at(type, name, key = nil) = "module.access_control_web-1.cloudflare_zero_trust_access_#{type}.#{name}[#{key ? key.to_json : 0}]"

    def app(host, **over) = { "account_id" => "acc", "name" => host, "domain" => host, "type" => "self_hosted", "session_duration" => "24h", "allowed_idps" => [ "otp" ], "auto_redirect_to_identity" => true, "app_launcher_visible" => true, "policies" => [ "p-office" ], "skip_interstitial" => false }.merge(over.transform_keys(&:to_s))

    def policy(list, **over) = { "id" => "p-#{list}", "account_id" => "acc", "name" => "op-works: #{list}", "decision" => "allow", "include" => [ { "email" => [ "jane@example.com" ], "everyone" => false, "ip" => [] } ], "require" => [] }.merge(over.transform_keys(&:to_s))

    let(:marks) { { "include" => [ { "email" => true } ] } }

    it "describes a new hostname: the list that gets in, how often it asks, and never an address" do
      facts = summary(protect, plan_of(planned(at("application", "host", "app.example.net"), "create", after: app("app.example.net").merge("policies" => [ nil ]), unknown: { "policies" => [ true ], "aud" => true }),
                                       planned(at("policy", "allow", "office"), "create", after: policy("office").except("id"), unknown: { "id" => true }, sensitive: marks),
                                       planned(at("application", "bypass", "app.example.net/up"), "create", after: app("app.example.net/up", policies: [ nil ], auto_redirect_to_identity: false, allowed_idps: nil), unknown: { "policies" => [ true ] }),
                                       planned(at("policy", "bypass"), "create", after: policy("bypass", decision: "bypass", include: [ { "everyone" => true } ]).except("id"))))
      expect(rows(facts)).to eq([ [ "Protected", "app.example.net", "Allow list office, signs in again after 24 hours" ], [ "Skips sign-in", "app.example.net/up" ] ])
      expect(effects(facts)).to eq([ "Anyone who can reach app.example.net/up gets in without signing in" ])
      expect(facts["complete"]).to be(true)
      expect(facts.to_json).not_to include("jane@example.com")
    end

    it "describes an edit of who gets in and for how long, and what losing protection or a bypass means" do
      held = { at("policy", "allow", "office") => policy("office"), at("policy", "allow", "friends") => policy("friends") }
      facts = summary(protect, plan_of(planned(at("application", "host", "app.example.net"), "update", before: app("app.example.net"), after: app("app.example.net", session_duration: "6h", policies: [ "p-friends" ])),
                                       planned(at("application", "host", "old.example.net"), "delete", before: app("old.example.net")), planned(at("application", "bypass", "app.example.net/up"), "delete", before: app("app.example.net/up")),
                                       planned(at("policy", "bypass"), "delete", before: policy("bypass")), held:))
      expect(rows(facts)).to eq([ [ "app.example.net signs in again after", "24 hours", "6 hours" ], [ "Who gets into app.example.net", "Allow list office", "Allow list friends" ],
                                  [ "old.example.net", "Protected", "No longer protected" ], [ "app.example.net/up", "Open to anyone", "Signs in" ] ])
      expect(effects(facts)).to eq([ "old.example.net is open to anyone who can reach it" ])
      expect(facts).to include("complete" => true, "destroys" => true)
      only = summary(protect, plan_of(planned(at("application", "host", "app.example.net"), "update", before: app("app.example.net"), after: app("app.example.net", session_duration: "6h")), held:))
      expect(only["complete"]).to be(true)
    end

    it "says that a hostname loses its sign-in, though Cloudflare has none for it and the plan does nothing" do
      host = { "allow" => "office", "session" => "24h", "bypass" => [] }
      had = ->(*names) { [ { "access_control" => { "tenant" => "ci", "name" => "web-1", "hostnames" => names.map { host.merge("hostname" => _1) } } } ] }
      protect.update!(state: "applied", files: had.("app.example.net", "old.example.net"), merge_sha: "c" * 40, merged_at: 2.hours.ago, **ChangeRequest.requested_by(operator))
      gone = change("access_control", root: "ci", files: had.("app.example.net"), path: "tf-config/tenants/ci/access_control_web-1.tf")
      facts = summary(gone, plan_of)
      expect(rows(facts)).to eq([ [ "old.example.net", "No longer protected", "Its sign-in isn't in Cloudflare now" ] ])
      expect(effects(facts)).to eq([ "old.example.net is open to anyone who can reach it" ])
      expect(facts).to include("complete" => true, "nothing" => false)

      gone.update!(merge_sha: "d" * 40, merged_at: 1.hour.ago, **ChangeRequest.requested_by(operator)) # as it is planned again once merged
      expect(rows(summary(gone, plan_of(planned(at("application", "host", "old.example.net"), "delete", before: app("old.example.net")))))).to eq([ [ "old.example.net", "Protected", "No longer protected" ] ])
      expect(AccessControl.taken_out(protect)).to be_empty
    end

    it "lists what it can't tell: an unknown policy, another way in, a policy with no hostname, another resource or setting" do
      host = at("application", "host", "app.example.net")
      [ planned(host, "create", after: app("app.example.net", policies: [ "p-unknown" ])), planned(host, "create", after: app("app.example.net").merge("policies" => [ nil ]), unknown: { "policies" => [ true ] }),
        planned(host, "create", after: app("app.example.net", name: "other")), planned(host, "create", after: app("app.example.net", cors_headers: [ { "allow_all_origins" => true } ])),
        planned(host, "update", before: app("app.example.net"), after: app("app.example.net", allowed_idps: [ "other" ])),
        planned(host, "update", before: app("app.example.net"), after: app("app.example.net").merge("policies" => [ nil ]), unknown: { "policies" => [ true ] }),
        planned(host, "update", before: app("app.example.net", policies: []), after: app("app.example.net")),
        planned(host, %w[delete create], before: app("app.example.net"), after: app("app.example.net")),
        planned(at("policy", "allow", "office"), "create", after: policy("office", include: [ { "everyone" => true } ])), planned(at("policy", "allow", "office"), "delete", before: policy("office")),
        planned(at("policy", "allow", "office"), "update", before: policy("office"), after: policy("office", decision: "bypass")), planned(at("policy", "bypass"), "create", after: policy("bypass")),
        planned(at("application", "bypass", "x/up"), "create", after: app("x/up", type: "ssh")), planned(at("application", "odd", "x"), "create", after: {}), planned("module.other.thing.x", "create", after: {}) ].each do |odd|
        expect(summary(protect, plan_of(odd))["also"].size).to eq(1), odd["address"]
      end
    end

    it "says who gets in from the plan, not from the request: two policies, or another one, are listed" do
      held = { at("policy", "allow", "office") => policy("office"), at("policy", "allow", "everyone") => policy("everyone", include: [ { "everyone" => true } ]) }
      host = at("application", "host", "app.example.net")
      made = planned(at("policy", "allow", "office"), "create", after: policy("office").except("id"), unknown: { "id" => true }, sensitive: marks)
      two = planned(host, "create", after: app("app.example.net", policies: [ nil, "p-everyone" ]), unknown: { "policies" => [ true, false ] })
      [ planned(host, "create", after: app("app.example.net", policies: %w[p-office p-everyone])), planned(host, "create", after: app("app.example.net", policies: [])), two,
        planned(host, "create", after: app("app.example.net").except("policies"), unknown: { "policies" => true }) ].each do |odd|
        facts = summary(protect, plan_of(odd, made, held:))
        expect(facts).to include("rows" => [], "complete" => false)
        expect(facts["also"].map { _1["address"] }).to include(host)
      end
      theirs = summary(protect, plan_of(planned(at("application", "bypass", "app.example.net/up"), "create", after: app("app.example.net/up", auto_redirect_to_identity: false, allowed_idps: nil)), held:))
      expect(theirs).to include("rows" => [], "effects" => [], "complete" => false)
    end

    it "lists an application named anything but its domain, though the name is by chance in its row" do
      held = { at("policy", "allow", "office") => policy("office"), at("policy", "bypass") => policy("bypass", id: "p-bypass", decision: "bypass", include: [ { "everyone" => true } ]) }
      facts = summary(protect, plan_of(planned(at("application", "host", "app.example.net"), "create", after: app("app.example.net", name: "office")), held:))
      expect(facts["also"].sole["changes"]).to include("name" => "name", "value" => "office")
      path = app("app.example.net/up", name: "sign-in", policies: [ "p-bypass" ], auto_redirect_to_identity: false, allowed_idps: nil)
      facts = summary(protect, plan_of(planned(at("application", "bypass", "app.example.net/up"), "create", after: path), held:))
      expect(facts["also"].sole["changes"]).to include("name" => "name", "value" => "sign-in")
    end

    it "doesn't say a path signs in when its hostname's protection goes with it" do
      deleted = [ planned(at("application", "host", "app.example.net"), "delete", before: app("app.example.net")), planned(at("application", "bypass", "app.example.net/up"), "delete", before: app("app.example.net/up")) ]
      facts = summary(protect, plan_of(*deleted))
      expect(rows(facts)).to eq([ [ "app.example.net", "Protected", "No longer protected" ] ])
      expect(effects(facts)).to eq([ "app.example.net is open to anyone who can reach it" ])
      expect(facts["complete"]).to be(true)
      expect(summary(protect, plan_of(deleted.last))).to include("rows" => [], "complete" => false) # nothing says its hostname is protected
    end

    it "says a list's addresses change without which, and for its save leaves them to the page" do
      update = planned(at("policy", "allow", "office"), "update", before: policy("office"), after: policy("office", include: [ { "email" => [ "sam@example.com" ], "everyone" => false, "ip" => [] } ]), sensitive: marks)
      facts = summary(protect, plan_of(update))
      expect(rows(facts)).to eq([ [ "Allow list office", "Its addresses change", "Which ones is a hidden value" ] ])
      save = change("access_list", root: "ci", files: [ { "access_list" => { "name" => "office", "addresses" => [ "sam@example.com" ], "roots" => [ "ci" ] } } ], path: "access_list/office")
      facts = summary(save, plan_of(update))
      expect(facts).to include("rows" => [], "complete" => true)
      expect(facts.to_json).not_to include("sam@example.com")
      expect(summary(save, plan_of(planned(at("policy", "allow", "other"), "update", before: policy("other"), after: policy("other")), planned("odd.thing", "create", after: {})))["also"].size).to eq(2)
    end
  end

  describe "services" do
    let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
    let(:services) { change("services", name: "db-1", files: [ { "services" => { "name" => "db-1" } } ], path: "tf-config/projects/fleet/instance_db-1.services.yml") }
    let(:route) { { "hostname" => "app.example.net", "vm" => "web-1", "port" => 3000, "scheme" => "http" } }

    def recap(changed: 0, failed: 0) = Runs::AnsibleWork::Recap.new(ok: 1, changed:, unreachable: 0, failed:)

    def facts_of(before, after, recaps: [ recap(changed: 3) ]) = described_class::ServiceRules::Facts.new(before:, after:, catalog:, recaps:)

    it "describes each input changed, a secret by its name, and never says nothing else changes" do
      postgres = { "app_user" => "app", "app_databases" => [ "app" ], "app_password" => { "secret" => "OLD" } }
      facts = summary(services, nil, services: facts_of({ "docker" => {}, "postgres" => postgres }, { "docker" => {}, "postgres" => postgres.merge("app_databases" => %w[app jobs], "app_password" => { "secret" => "NEW" }, "data_volume" => "data") }))
      expect(rows(facts)).to eq([ [ "PostgreSQL: Databases", "app", "app, jobs" ], [ "PostgreSQL: Application user's password", "secret OLD", "secret NEW" ], [ "PostgreSQL data directory", "System disk", "Volume data" ] ])
      expect(effects(facts)).to eq([ "3 things to change on db-1" ])
      expect(facts).to include("complete" => false, "nothing" => false, "log" => false, "services_before" => include("docker" => {}))
    end

    it "says that an input had no value before" do
      policy = { "method" => "pg_dump", "databases" => [ "app" ], "interval" => "daily", "at" => "03:00" }
      facts = summary(services, nil, services: facts_of({ "backup_agent" => policy }, { "backup_agent" => policy.merge("keep_full" => 4) }))
      expect(rows(facts).map { _1.drop(1) }).to eq([ [ "Not set", "4" ] ])
    end

    it "describes what a removal stops, by what each service does when it goes" do
      before = { "docker" => {}, "github_runner" => { "target" => "example/app" }, "cloudflare_tunnel" => { "tunnel_name" => "lab", "routes" => [ route ] } }
      facts = summary(services, nil, services: facts_of(before, {}, recaps: [ recap(changed: 1) ]))
      expect(rows(facts)).to eq([ [ "Service", "Docker", "No longer managed", "It stays on db-1 and keeps running" ], [ "Service", "GitHub Actions runner", "Deleted" ], [ "Service", "Cloudflare Tunnel", "Deleted" ],
                                  [ "app.example.net", "web-1, port 3000", "Deleted" ] ])
      expect(effects(facts)).to eq([ "Each runner finishes its job first", "app.example.net stops working", "1 thing to change on db-1" ])
    end

    it "says to read the log when any check didn't finish, and that one found nothing" do
      unfinished = summary(services, nil, services: facts_of({}, { "docker" => {} }, recaps: [ nil, recap ]))
      expect(effects(unfinished)).to eq([ "The check didn't finish. Read the log before approving." ])
      expect(unfinished).to include("log" => true, "complete" => false)
      expect(effects(summary(services, nil, services: facts_of({}, {}, recaps: [ recap(failed: 1) ])))).to eq([ "The check didn't finish. Read the log before approving." ])
      same = summary(services, nil, services: facts_of({ "docker" => {} }, { "docker" => {} }, recaps: [ recap ]))
      expect(effects(same)).to eq([ "The check found nothing to change on db-1" ])
      expect(same["rows"]).to be_empty
    end

    it "counts what every check would change, a removal's own too" do
      facts = summary(services, nil, services: facts_of({ "docker" => {} }, {}, recaps: [ recap(changed: 4), recap ]))
      expect(effects(facts)).to eq([ "4 things to change on db-1" ])
    end

    it "says a record points at this tunnel only when it is this tunnel's own" do
      address = %(module.tunnel_db-1.cloudflare_record.route["app.example.net"])
      cname = ->(content, **over) { record("app.example.net", type: "CNAME", content:, ttl: 1, proxied: true, **over) }
      held = { "module.tunnel_db-1.cloudflare_zero_trust_tunnel_cloudflared.this" => { "id" => "t-1", "name" => "lab" } }
      put = ->(before, after) { rows(summary(services, plan_of(planned(address, "update", before:, after:), held:), services: facts_of({}, {}))) }
      expect(put.(cname.("t-9.cfargotunnel.com"), cname.("t-1.cfargotunnel.com"))).to eq([ [ "app.example.net's DNS record", "Points at t-9.cfargotunnel.com", "Points at this tunnel again" ] ])
      expect(put.(cname.("t-1.cfargotunnel.com"), cname.("t-9.cfargotunnel.com"))).to eq([ [ "app.example.net's DNS record", "Points at this tunnel", "Points at t-9.cfargotunnel.com" ] ])
      expect(put.(cname.("t-1.cfargotunnel.com", proxied: false), cname.("t-1.cfargotunnel.com"))).to eq([ [ "app.example.net's DNS record", "Not through Cloudflare's proxy", "Through Cloudflare's proxy" ] ])
      expect(put.(cname.("t-1.cfargotunnel.com", allow_overwrite: nil), cname.("t-1.cfargotunnel.com"))).to be_empty
    end

    it "describes a tunnel's routes with its Terraform, and lists what a route never changes" do
      tunnel = "module.tunnel_db-1"
      old = route.merge("hostname" => "old.example.net")
      kept = route.merge("hostname" => "kept.example.net")
      before = { "cloudflare_tunnel" => { "tunnel_name" => "lab", "routes" => [ old, kept, route.merge("hostname" => "moved.example.net") ] } }
      after = { "cloudflare_tunnel" => { "tunnel_name" => "lab", "routes" => [ route, kept, route.merge("hostname" => "moved.example.net", "port" => 443, "scheme" => "https") ] } }
      cname = ->(host) { record(host, type: "CNAME", content: "id.cfargotunnel.com", ttl: 1, proxied: true) }
      plan = plan_of(planned(%(#{tunnel}.cloudflare_record.route["app.example.net"]), "create", after: cname.("app.example.net")), planned(%(#{tunnel}.cloudflare_record.route["old.example.net"]), "delete", before: cname.("old.example.net")),
                     planned(%(#{tunnel}.cloudflare_record.route["kept.example.net"]), "update", before: cname.("kept.example.net").merge("content" => "x"), after: cname.("kept.example.net")),
                     planned(%(#{tunnel}.cloudflare_record.route["extra.example.net"]), "create", after: cname.("extra.example.net")),
                     held: { "#{tunnel}.cloudflare_zero_trust_tunnel_cloudflared.this" => { "id" => "id", "name" => "lab" } })
      facts = summary(services, plan, services: facts_of(before, after))
      expect(rows(facts)).to eq([ [ "old.example.net", "web-1, port 3000", "Deleted" ], [ "moved.example.net", "web-1, port 3000", "web-1, port 443 (HTTPS)" ], [ "app.example.net", "web-1, port 3000" ],
                                  [ "kept.example.net's DNS record", "Points at x", "Points at this tunnel again" ], [ "New hostname", "extra.example.net" ] ])
      expect(effects(facts)).to eq([ "old.example.net stops working", "3 things to change on db-1" ])
      expect(facts).to include("also" => [], "complete" => false, "destroys" => true)
      odd = plan_of(planned("#{tunnel}.cloudflare_zero_trust_tunnel_cloudflared.this", "update", before: { "name" => "a" }, after: { "name" => "b" }), planned("module.other.thing.x", "create", after: {}),
                    planned(%(#{tunnel}.cloudflare_record.route["x"]), "create", after: record("x")), outputs: { "tunnel_db-1_credential" => { "actions" => [ "update" ], "after_sensitive" => true } })
      expect(summary(services, odd, services: facts_of(before, after))["also"].size).to eq(4)
    end

    it "describes an install's tunnel, its secret never read" do
      secret = "tunnel-secret-value"
      plan = plan_of(planned("module.tunnel_db-1.random_bytes.secret", "create", after: { "length" => 32 }, unknown: { "base64" => true, "hex" => true }),
                     planned("module.tunnel_db-1.cloudflare_zero_trust_tunnel_cloudflared.this", "create", after: { "account_id" => "acc", "name" => "lab", "secret" => secret, "config_src" => "local" }, unknown: { "id" => true, "cname" => true, "tunnel_token" => true }, sensitive: { "secret" => true }),
                     outputs: { "tunnel_db-1_credential" => { "actions" => [ "create" ], "after_sensitive" => true } })
      facts = summary(services, plan, services: facts_of({}, { "cloudflare_tunnel" => { "tunnel_name" => "lab", "routes" => [ route ] } }))
      expect(rows(facts)).to eq([ [ "Installs", "Cloudflare Tunnel", "Tunnel name: lab" ], [ "app.example.net", "web-1, port 3000" ], [ "New tunnel", "lab" ] ])
      expect(facts["also"]).to be_empty
      expect(facts.to_json).not_to include(secret)
    end
  end
end
