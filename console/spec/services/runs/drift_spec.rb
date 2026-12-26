require "rails_helper"

# Drift for an instance (P1-DRIFT, FR-1.2, AC-1.2), from a plan's JSON.
RSpec.describe Runs::Drift do
  def change(type, before, after, unknown: {}, address: "module.sandbox", mode: "managed", actions: [ "update" ], sensitive: {})
    { "module_address" => address, "address" => "#{address}.#{type}.this", "mode" => mode, "type" => type,
      "change" => { "actions" => actions, "before" => before, "after" => after, "after_unknown" => unknown,
                    "before_sensitive" => sensitive, "after_sensitive" => sensitive } }
  end

  def vm_at = "module.sandbox.vsphere_virtual_machine.this"

  let(:vm) { { "num_cpus" => 2, "memory" => 4096, "disk" => [ { "size" => 40 } ], "power_state" => "on", "default_ip_address" => "192.0.2.22" } }

  it "tells a hand change in vSphere from a change in git not applied yet, in the units people read (AC-1.2)" do
    plan = {
      "resource_drift" => [ change("vsphere_virtual_machine", vm, vm.merge("memory" => 6144, "power_state" => "off", "default_ip_address" => "192.0.2.99")) ],
      "resource_changes" => [ change("vsphere_virtual_machine", vm.merge("memory" => 6144), vm.merge("memory" => 6144, "num_cpus" => 4, "disk" => [ { "size" => 60 } ])) ]
    }
    expect(described_class.new(plan).for("module.sandbox")).to eq([
      { "kind" => "outside", "resource" => vm_at, "setting" => "Memory", "from" => "4 GB", "to" => "6 GB", "stays" => true }, # main says 6 GB too
      { "kind" => "unapplied", "resource" => vm_at, "setting" => "vCPU", "from" => "2", "to" => "4" },
      { "kind" => "unapplied", "resource" => vm_at, "setting" => "Disk", "from" => "40 GB", "to" => "60 GB" }
    ])
    expect(described_class.new(plan).for("module.fleet")).to eq([])
  end

  # What the first apply of a new instance leaves: hashicorp/vsphere 2.12.0 and cloudflare/cloudflare 4.52.8 set both to
  # the empty list they read, which the plugin SDK writes as the planned null on an apply, and as it is on a refresh.
  it "doesn't take what nobody set, read as null at first and as empty afterwards, for a change made outside" do
    made = vm.merge("pci_device_id" => nil, "annotation" => nil, "vapp" => {})
    record = { "content" => "192.0.2.22", "tags" => nil }
    drift = ->(*changes) { described_class.new({ "resource_drift" => changes }).for("module.sandbox") }
    expect(drift.(change("vsphere_virtual_machine", made, made.merge("pci_device_id" => [], "annotation" => "", "vapp" => nil)), change("cloudflare_record", record, record.merge("tags" => [])))).to eq([])

    names = ->(before, after) { drift.(change("cloudflare_record", { "tags" => before }, { "tags" => after })).flat_map { _1["names"] } }
    expect([ names.(nil, [ "by-hand" ]), names.([], [ "by-hand" ]), names.([ "ours" ], []), names.([ "ours" ], nil), names.(nil, false), names.(nil, 0) ]).to all(eq([ "tags" ]))
    expect(drift.(change("vsphere_virtual_machine", made, made.merge("pci_device_id" => [ "0000:03:00.0" ], "annotation" => ""))))
      .to eq([ { "kind" => "outside", "resource" => vm_at, "setting" => "Other settings", "names" => [ "pci_device_id" ], "stays" => true } ])
    expect(described_class.new({ "resource_changes" => [ change("cloudflare_record", { "tags" => nil }, { "tags" => [] }) ] }).for("module.sandbox").sole["names"]).to eq([ "tags" ]) # git's own is as before
  end

  # APPLY-MAIN: Put it back is offered only for what applying main puts right.
  it "says which outside changes main leaves as they are, and what differs outside the instances" do
    hand = change("vsphere_virtual_machine", vm.merge("annotation" => "a"), vm.merge("memory" => 6144, "annotation" => "b"))
    back = change("vsphere_virtual_machine", vm.merge("memory" => 6144, "annotation" => "b"), vm.merge("annotation" => "b"))
    expect(described_class.new({ "resource_drift" => [ hand ], "resource_changes" => [ back ] }).for("module.sandbox").map { _1.values_at("setting", "stays") }).to eq([ [ "Memory", nil ], [ "Other settings", true ] ])
    gone = change("cloudflare_record", { "content" => "192.0.2.22" }, nil, actions: [ "delete" ])
    expect(described_class.new({ "resource_drift" => [ gone ] }).for("module.sandbox").sole["stays"]).to be(true)
    again = gone.merge("change" => { "actions" => [ "create" ], "before" => nil, "after" => {} })
    expect(described_class.new({ "resource_drift" => [ gone ], "resource_changes" => [ again ] }).for("module.sandbox").first).not_to have_key("stays")

    disk = { "module_address" => nil, "address" => "vsphere_virtual_disk.old_logs", "mode" => "managed", "type" => "vsphere_virtual_disk" }
    grown = disk.merge("change" => { "actions" => [ "update" ], "before" => { "size" => 10 }, "after" => { "size" => 20 } })
    back = disk.merge("change" => { "actions" => [ "update" ], "before" => { "size" => 20 }, "after" => { "size" => 10 } })
    found = ->(json) { described_class.new({ "resource_drift" => [ grown, hand ] }.merge(json)).elsewhere([ "module.sandbox" ]) }
    expect(found.({ "resource_changes" => [ back ] })).to eq([ { "kind" => "outside", "resource" => "vsphere_virtual_disk.old_logs", "setting" => "Other settings", "names" => [ "size" ] } ])
    expect(found.({})).to eq([]) # nothing puts it back
  end

  it "names other differing attributes without their values, which may hold tokens" do
    token = "fleet-pre-registration-token-1234567890"
    plan = { "resource_changes" => [ change("vsphere_virtual_machine", vm.merge("extra_config" => { "guestinfo.userdata" => "old" }, "annotation" => "a"),
                                            vm.merge("extra_config" => { "guestinfo.userdata" => token }, "annotation" => "b")) ] }
    drift = described_class.new(plan).for("module.sandbox")
    expect(drift).to eq([ { "kind" => "unapplied", "resource" => vm_at, "setting" => "Other settings", "names" => %w[annotation extra_config] } ])
    expect(drift.to_json).not_to include(token)
  end

  it "says when git's value is known only after apply, reads the DNS record, and skips data sources and no-ops" do
    plan = { "resource_changes" => [
      change("cloudflare_record", { "content" => "192.0.2.22", "proxied" => false, "modified_on" => "x" }, { "content" => nil, "proxied" => true, "modified_on" => "y" },
             unknown: { "content" => true }),
      change("vsphere_virtual_machine", vm, vm.merge("memory" => 1536)).merge("mode" => "data"),
      change("vsphere_virtual_machine", vm, vm, actions: [ "no-op" ])
    ] }
    expect(described_class.new(plan).for("module.sandbox")).to eq([
      { "kind" => "unapplied", "resource" => "module.sandbox.cloudflare_record.this", "setting" => "DNS address", "from" => "192.0.2.22", "to" => "known after apply" },
      { "kind" => "unapplied", "resource" => "module.sandbox.cloudflare_record.this", "setting" => "Proxied by Cloudflare", "from" => "no", "to" => "yes" }
    ])
    renamed = { "resource_drift" => [ change("vsphere_virtual_machine", vm.merge("name" => "sandbox", "guest_id" => "debian11_64Guest"),
                                             vm.merge("name" => "sandbox-old", "guest_id" => "other5xLinux64Guest")),
                                      change("cloudflare_record", { "name" => "sandbox-vm" }, { "name" => "sandbox" }) ] }
    expect(described_class.new(renamed).for("module.sandbox").map { _1.values_at("setting", "from", "to") }).to eq([
      [ "Name in vSphere", "sandbox", "sandbox-old" ], [ "Guest OS ID", "debian11_64Guest", "other5xLinux64Guest" ], [ "DNS name", "sandbox-vm", "sandbox" ]
    ])
    expect(described_class::GB.(1536)).to eq("1.5 GB")
    expect(described_class::GB.(nil)).to be_nil
    expect(described_class::SETTINGS["cloudflare_record"]["proxied"].read.(nil)).to be_nil
  end

  it "shows a hand change once: the update that only puts it back is the same difference (R79-1)" do
    plan = {
      "resource_drift" => [ change("vsphere_virtual_machine", vm, vm.merge("memory" => 6144)) ],
      "resource_changes" => [ change("vsphere_virtual_machine", vm.merge("memory" => 6144), vm.merge("num_cpus" => 4)) ]
    }
    expect(described_class.new(plan).for("module.sandbox")).to eq([
      { "kind" => "outside", "resource" => vm_at, "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" },
      { "kind" => "unapplied", "resource" => vm_at, "setting" => "vCPU", "from" => "2", "to" => "4" }
    ])
    git_too = { "resource_drift" => plan["resource_drift"],
                "resource_changes" => [ change("vsphere_virtual_machine", vm.merge("memory" => 6144), vm.merge("memory" => 8192)) ] }
    expect(described_class.new(git_too).for("module.sandbox").last).to include("kind" => "unapplied", "from" => "6 GB", "to" => "8 GB")
  end

  it "shows a replace, a resource created or deleted in git, and one deleted by hand, as whole-resource rows (R79-2, R79-3)" do
    dns = { "content" => "192.0.2.22", "name" => "sandbox-vm", "type" => "A" }
    plan = {
      "resource_drift" => [ change("cloudflare_record", dns, nil, actions: %w[delete]) ],
      "resource_changes" => [
        change("vsphere_virtual_machine", vm, vm.merge("guest_id" => "other5xLinux64Guest"), actions: %w[delete create]),
        change("cloudflare_record", nil, dns, actions: %w[create]),
        change("vsphere_virtual_machine", vm, nil, actions: %w[delete], address: "module.sandbox.module.extra"),
        change("vsphere_virtual_machine", vm, vm, actions: %w[no-op])
      ]
    }
    expect(described_class.new(plan).for("module.sandbox").map { _1.values_at("kind", "setting", "change", "to") }).to eq([
      [ "outside", "Whole resource", "Deleted outside Terraform", nil ],
      [ "unapplied", "Whole resource", "Would be replaced", nil ],
      [ "unapplied", "Guest OS ID", nil, "other5xLinux64Guest" ],
      [ "unapplied", "Whole resource", "Would be created", nil ]
    ])
    expect(described_class.new(plan).for("module.sandbox.module.extra").map { _1["change"] }).to eq([ "Would be deleted" ])
    expect(described_class.new({ "resource_changes" => [ change("vsphere_virtual_machine", vm, vm, actions: %w[weird]) ] }).for("module.sandbox"))
      .to eq([ { "kind" => "unapplied", "resource" => vm_at, "setting" => "Whole resource", "change" => "Would change" } ])
  end

  it "never keeps a value the plan marks sensitive, even for a named setting (R79-4)" do
    plan = { "resource_changes" => [
      change("cloudflare_record", { "content" => "old-secret" }, { "content" => "new-secret" }, sensitive: { "content" => true }),
      change("vsphere_virtual_machine", vm, vm.merge("memory" => 8192), address: "module.whole").tap { _1["change"]["after_sensitive"] = true },
      change("vsphere_virtual_machine", vm, vm.merge("disk" => [ { "size" => 60 } ]), address: "module.disk", sensitive: { "disk" => [ { "size" => true } ] })
    ] }
    drift = %w[module.sandbox module.whole module.disk].flat_map { described_class.new(plan).for(_1) }
    expect(drift.map { _1.values_at("setting", "from", "to") }).to eq([ [ "DNS address", "(sensitive)", "(sensitive)" ], [ "Memory", "(sensitive)", "(sensitive)" ],
                                                                        [ "Disk", "(sensitive)", "(sensitive)" ] ])
    expect(drift.to_json).not_to include("secret")
  end

  it "lists a setting by name when it reads the same both ways, and reads nested unknowns as known after apply (R79-5)" do
    disks = vm.merge("disk" => [ { "size" => 40, "io_share_count" => 1000 } ])
    plan = { "resource_changes" => [
      change("vsphere_virtual_machine", vm, disks),
      change("cloudflare_record", { "content" => "192.0.2.22" }, { "content" => "192.0.2.22" }, unknown: { "content" => [ true ] })
    ] }
    expect(described_class.new(plan).for("module.sandbox").map { _1.values_at("setting", "to", "names") }).to eq([
      [ "Other settings", nil, %w[disk] ], [ "DNS address", "known after apply", nil ]
    ])
  end

  it "skips what the modules ignore_changes outside Terraform, but not in git (R79-6)" do
    cleared = vm.merge("extra_config" => {})
    configured = vm.merge("extra_config" => { "guestinfo.userdata" => "x" })
    outside = { "resource_drift" => [ change("vsphere_virtual_machine", configured, cleared) ] }
    expect(described_class.new(outside).for("module.sandbox")).to eq([])
    unapplied = { "resource_changes" => [ change("vsphere_virtual_machine", cleared, configured) ] }
    expect(described_class.new(unapplied).for("module.sandbox").first["names"]).to eq(%w[extra_config])
  end

  it "skips the source, datacenter and controller counts modules/vm ignores after creation (VM-ONE-SHAPE)" do
    created = vm.merge("ovf_deploy" => [ { "local_ovf_path" => "/rails/storage/images/d.ova" } ], "datacenter_id" => "ha-datacenter", "scsi_controller_count" => 1,
                       "sata_controller_count" => 0, "ide_controller_count" => 2, "nvme_controller_count" => 0)
    seen = vm.merge("ovf_deploy" => [], "datacenter_id" => nil, "scsi_controller_count" => 2, "sata_controller_count" => 1, "ide_controller_count" => 0, "nvme_controller_count" => 1)
    expect(described_class.new({ "resource_drift" => [ change("vsphere_virtual_machine", created, seen) ] }).for("module.sandbox")).to eq([])
  end

  it "leaves out any creation of the rebuild marker, which changes nothing, but shows its update (VOLUME-REBUILD; review of #359)" do
    marker = ->(input, actions: %w[create]) { change("terraform_data", nil, { "input" => input }, actions:).merge("name" => "rebuild", "address" => "module.sandbox.terraform_data.rebuild") }
    expect(described_class.new({ "resource_changes" => [ marker.(nil) ] }).for("module.sandbox")).to eq([])
    expect(described_class.new({ "resource_changes" => [ marker.("42") ] }).for("module.sandbox")).to eq([])
    expect(described_class.new({ "resource_changes" => [ marker.("42", actions: %w[update]) ] }).for("module.sandbox").map { _1["resource"] }).to eq([ "module.sandbox.terraform_data.rebuild" ])
  end
end
