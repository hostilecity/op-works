require "rails_helper"

# Drift for an instance (P1-DRIFT, FR-1.2, AC-1.2), from a plan's JSON.
RSpec.describe Runs::Drift do
  def change(type, before, after, unknown: {}, address: "module.sandbox", mode: "managed", actions: [ "update" ])
    { "module_address" => address, "mode" => mode, "type" => type,
      "change" => { "actions" => actions, "before" => before, "after" => after, "after_unknown" => unknown } }
  end

  let(:vm) { { "num_cpus" => 2, "memory" => 4096, "disk" => [ { "size" => 40 } ], "power_state" => "on", "default_ip_address" => "192.0.2.22" } }

  it "tells a hand change in vSphere from a change in git not applied yet, in the units people read (AC-1.2)" do
    plan = {
      "resource_drift" => [ change("vsphere_virtual_machine", vm, vm.merge("memory" => 6144, "power_state" => "off", "default_ip_address" => "192.0.2.99")) ],
      "resource_changes" => [ change("vsphere_virtual_machine", vm.merge("memory" => 6144), vm.merge("memory" => 6144, "num_cpus" => 4, "disk" => [ { "size" => 60 } ])) ]
    }
    expect(described_class.new(plan).for("module.sandbox")).to eq([
      { "kind" => "outside", "resource" => "vsphere_virtual_machine", "setting" => "Memory", "from" => "4 GB", "to" => "6 GB" },
      { "kind" => "unapplied", "resource" => "vsphere_virtual_machine", "setting" => "CPUs", "from" => "2", "to" => "4" },
      { "kind" => "unapplied", "resource" => "vsphere_virtual_machine", "setting" => "Disk", "from" => "40 GB", "to" => "60 GB" }
    ])
    expect(described_class.new(plan).for("module.fleet")).to eq([])
  end

  it "names other differing attributes without their values, which may hold tokens" do
    token = "fleet-pre-registration-token-1234567890"
    plan = { "resource_changes" => [ change("vsphere_virtual_machine", vm.merge("extra_config" => { "guestinfo.userdata" => "old" }, "annotation" => "a"),
                                            vm.merge("extra_config" => { "guestinfo.userdata" => token }, "annotation" => "b")) ] }
    drift = described_class.new(plan).for("module.sandbox")
    expect(drift).to eq([ { "kind" => "unapplied", "resource" => "vsphere_virtual_machine", "setting" => "Other settings", "names" => %w[annotation extra_config] } ])
    expect(drift.to_json).not_to include(token)
  end

  it "says when git's value is known only after apply, reads the DNS record, and skips data sources and other actions" do
    plan = { "resource_changes" => [
      change("cloudflare_record", { "content" => "192.0.2.22", "proxied" => false, "modified_on" => "x" }, { "content" => nil, "proxied" => true, "modified_on" => "y" },
             unknown: { "content" => true }),
      change("vsphere_virtual_machine", vm, vm.merge("memory" => 1536)).merge("mode" => "data"),
      change("vsphere_virtual_machine", vm, nil, actions: [ "delete" ])
    ] }
    expect(described_class.new(plan).for("module.sandbox")).to eq([
      { "kind" => "unapplied", "resource" => "cloudflare_record", "setting" => "DNS address", "from" => "192.0.2.22", "to" => "known after apply" },
      { "kind" => "unapplied", "resource" => "cloudflare_record", "setting" => "Proxied by Cloudflare", "from" => "no", "to" => "yes" }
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
end
