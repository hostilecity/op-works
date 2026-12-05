require "rails_helper"

# What an approval binds to (P2-APPROVE-APPLY, FR-S.2): the plan's fingerprint.
RSpec.describe Runs::TerraformPlan, "#fingerprint" do
  def change(address = "module.web.vsphere_virtual_machine.this", actions: [ "update" ], before: { "num_cpus" => 1 }, after: { "num_cpus" => 2 }, **extra)
    { "address" => address, "module_address" => address[/\Amodule\.[^.]+/], "mode" => "managed", "type" => "vsphere_virtual_machine",
      "change" => { "actions" => actions, "before" => before, "after" => after, "after_unknown" => {}, "after_sensitive" => {} } }.merge(extra)
  end

  def print(*changes, outputs: {}) = described_class.new("resource_changes" => changes, "output_changes" => outputs).fingerprint

  it "is keyed, and leaves out what moves between two plans of the same change" do
    base = print(change)
    expect(base).to match(/\A\h{64}\z/)
    expect(base).not_to eq(Digest::SHA256.hexdigest([ [ change ], [] ].to_json))
    expect(print(change(before: { "num_cpus" => 1, "uuid" => "other" }))).to eq(base) # refreshed values
    expect(print(change, change("module.web.data", actions: [ "read" ], mode: "data"), change("module.db.x", actions: [ "no-op" ]))).to eq(base)
    expect(print(change, outputs: { "web-ipv4" => { "actions" => [ "no-op" ], "after" => "192.0.2.1" } })).to eq(base)
  end

  it "differs for any difference in what the plan would do" do
    base = print(change)
    [
      print(change(after: { "num_cpus" => 4 })), print(change(actions: %w[delete create])), print(change("module.web2.vsphere_virtual_machine.this")),
      print(change.deep_merge("change" => { "after_unknown" => { "uuid" => true } })), print(change.deep_merge("change" => { "after_sensitive" => { "num_cpus" => true } })),
      print(change, outputs: { "web-ipv4" => { "actions" => [ "create" ], "after" => nil } }), print(change, change("module.db.vsphere_virtual_machine.this"))
    ].each { expect(_1).not_to eq(base) }
  end

  it "doesn't depend on order, and tells a deposed object from the current one at the same address (review R88-6)" do
    a = change
    b = change("module.db.vsphere_virtual_machine.this")
    expect(print(a, b)).to eq(print(b, a))
    current = change(actions: [ "delete" ])
    deposed = change(actions: [ "delete" ], "deposed" => "00000001")
    expect(print(current, deposed)).to eq(print(deposed, current))
    expect(print(current, deposed)).not_to eq(print(current, current))
  end
end
