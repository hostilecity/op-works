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
    read = ->(ip) { change(before: { "num_cpus" => 1, "memory" => 2048, "default_ip_address" => ip }, after: { "num_cpus" => 2, "memory" => 2048, "default_ip_address" => ip }) }
    expect(print(read.("192.0.2.1"))).to eq(print(read.("192.0.2.2"))) # refreshed values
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

  # What a plan carries on of the thing as it is, which moves by itself between the approval and the merged commit's plan.
  describe "the settings that only report on it" do
    let(:settings) { Runs::PlanSettings }
    let(:vm) { old_vm("web").merge(before) }
    let(:before) do
      { "change_version" => "2026-12-23T12:47:00Z", "guest_ip_addresses" => [ "192.0.2.10", "fe80::1" ], "vmware_tools_status" => "guestToolsRunning", "vmx_path" => "web/web.vmx", "imported" => false,
        "uuid" => "u", "moid" => "7", "reboot_required" => false, "vapp_transport" => [] }
    end

    # A rename of it, with marks as Terraform writes them: one for each item of a list.
    def renamed(over = {}, after: {}, unknown: {}, sensitive: {}, actions: "update")
      was = vm.merge(over)
      marks = { "guest_ip_addresses" => was["guest_ip_addresses"].map { false } }
      planned("module.web.vsphere_virtual_machine.this", actions, before: was, after: was.merge("name" => "shop").merge(after), unknown: marks.merge(unknown), sensitive: marks.merge(sensitive))
    end

    def update(type, was, now = was) = planned("module.web.#{type}.this", "update", before: was, after: now.merge("name" => "shop"))

    it "are left out: an address Docker adds, the configuration's version and VMware Tools' state" do
      { "guest_ip_addresses" => %w[192.0.2.10 fe80::2 172.17.0.1], "change_version" => "2026-12-23T12:58:00Z", "vmware_tools_status" => "guestToolsNotRunning", "default_ip_address" => "fe80::1",
        "vmx_path" => "web_1/web.vmx", "imported" => true }.each do |key, now|
        expect(print(renamed({ key => now }))).to eq(print(renamed)), key
      end
      modified = record("web-vm").merge("modified_on" => "a", "metadata" => { "auto_added" => "false" })
      expect(print(update("cloudflare_record", modified.merge("modified_on" => "b")))).to eq(print(update("cloudflare_record", modified)))
    end

    # Each setting is on one side or the other on purpose: a new one of the provider's has to be put on one here.
    it "are these, and every other one of the provider's is bound to" do
      left_out = settings::PROVIDER_ONLY.to_h { |type, keys| [ type, keys.select { settings.reported?(type, _1) && !_1.include?("[]") } ] }.reject { _2.empty? }
      expect(left_out).to eq(
        "vsphere_virtual_machine" => %w[change_version default_ip_address guest_ip_addresses imported vmware_tools_status vmx_path], "vsphere_host_port_group" => %w[ports],
        "cloudflare_record" => %w[created_on hostname metadata modified_on proxiable], "cloudflare_zero_trust_access_application" => %w[aud],
        "cloudflare_zero_trust_tunnel_cloudflared" => %w[cname tunnel_token], "random_bytes" => %w[base64 hex], "terraform_data" => %w[output]
      )
      expect(settings::BINDING.flat_map { |type, keys| keys - settings::PROVIDER_ONLY.fetch(type) }).to be_empty
    end

    it "aren't what shows what the apply would do: which VM, disk or card, a restart, or that it is off" do
      { "id" => "other", "uuid" => "other", "moid" => "8", "reboot_required" => true, "power_state" => "off", "vapp_transport" => %w[iso],
        "disk" => [ vm["disk"].first.merge("uuid" => "other") ], "network_interface" => [ vm["network_interface"].first.merge("key" => 4001) ] }.each do |key, now|
        expect(print(renamed({ key => now }))).not_to eq(print(renamed)), key
      end
      group = { "name" => "g", "key" => "k", "computed_policy" => { "allow_promiscuous" => "false" }, "ports" => [] }
      expect(print(update("vsphere_host_port_group", group.merge("ports" => [ { "key" => "1" } ])))).to eq(print(update("vsphere_host_port_group", group)))
      expect(print(update("vsphere_host_port_group", group.merge("computed_policy" => { "allow_promiscuous" => "true" })))).not_to eq(print(update("vsphere_host_port_group", group)))
    end

    it "keep VMware Tools' state when a card changes: without Tools, the VM is restarted to replace one" do
      card = { "network_interface" => [ vm["network_interface"].first.merge("adapter_type" => "e1000") ] }
      expect(print(renamed({ "vmware_tools_status" => "guestToolsNotRunning" }, after: card))).not_to eq(print(renamed(after: card)))
    end

    it "are never one that a file can set, or that the tables don't have" do
      expect(settings::PROVIDER_ONLY.flat_map { |type, keys| keys & (settings::READABLE.fetch(type, []) + settings::DEFAULTS.fetch(type, {}).keys + settings::PICKED.fetch(type, [])) }).to be_empty
      [ *vm.keys - before.keys - %w[name default_ip_address], *settings::DEFAULTS.fetch("vsphere_virtual_machine").keys.grep_v(/\[\]/), "annotation", "guest_ip_addresses_wanted", "new_setting" ].uniq.each do |key|
        expect(print(renamed({ key => "other" }))).not_to eq(print(renamed)), key # the same before and after, as a report would be
      end
    end

    it "are all kept for a type that isn't listed" do
      was = { "change_version" => "a", "guest_ip_addresses" => [], "created_on" => "x" }
      was.each_key { |key| expect(print(update("vsphere_vapp_container", was.merge(key => "other")))).not_to eq(print(update("vsphere_vapp_container", was))), key }
    end

    it "are kept when the plan sets one, doesn't know it yet, or hides it" do
      base = print(renamed)
      expect(print(renamed(after: { "imported" => true }))).not_to eq(base)
      expect(print(renamed(after: { "guest_ip_addresses" => nil }, unknown: { "guest_ip_addresses" => true }))).not_to eq(base)
      expect(print(renamed(unknown: { "guest_ip_addresses" => [ false, true ] }))).not_to eq(base)
      expect(print(renamed(unknown: { "change_version" => true }))).not_to eq(base)
      inside = ->(value) { print(update("cloudflare_record", { "metadata" => { "note" => value } }).tap { _1["change"]["after_sensitive"] = { "metadata" => { "note" => true } } }) }
      expect(inside.("a")).not_to eq(inside.("b"))
      hidden = ->(version) { print(renamed({ "change_version" => version }, sensitive: { "change_version" => true })) }
      expect(hidden.("a")).not_to eq(hidden.("b"))
      whole = ->(version) { print(renamed({ "change_version" => version }).tap { _1["change"]["after_sensitive"] = true }) }
      expect(whole.("a")).not_to eq(whole.("b"))
      token = ->(value) { print(update("cloudflare_zero_trust_tunnel_cloudflared", { "tunnel_token" => value }).tap { _1["change"]["after_sensitive"] = { "tunnel_token" => true } }) }
      expect(token.("a")).not_to eq(token.("b"))
    end

    it "are kept for what is made or made again, and what follows from an address is bound to all the same" do
      %w[create delete].permutation.each { |actions| expect(print(renamed({ "change_version" => "b" }, actions:))).not_to eq(print(renamed(actions:))) }
      dns = ->(address) { print(renamed({ "default_ip_address" => address }), planned("module.web.cloudflare_record.this[0]", "update", before: record("web-vm"), after: record("shop-vm", content: address))) }
      expect(dns.("192.0.2.10")).not_to eq(dns.("192.0.2.11"))
    end
  end

  # What the plan says a setting becomes doesn't say what the apply does: that takes what it is now too.
  describe "what an update changes, and what from" do
    def grown(disk: 20, volumes: [], **was)
      vm = ->(size, **over) { old_vm("web", disk: size, volumes:, **over) }
      planned("module.web.vsphere_virtual_machine.this", "update", before: vm.(disk, **was), after: vm.(40))
    end

    it "is bound to: a CPU or memory changed by hand since, which the plan puts back with the VM off" do
      expect(print(grown)).to eq(print(grown))
      [ { cpus: 1 }, { memory: 2048 }, { enable_disk_uuid: true }, { annotation: "by hand" } ].each { |was| expect(print(grown(**was))).not_to eq(print(grown)), was.to_s }
    end

    it "is bound to with what it was: approving 20 to 40 isn't approving 30 to 40" do
      expect(print(grown(disk: 30))).not_to eq(print(grown))
      dns = ->(from) { print(planned("module.web.cloudflare_record.this[0]", "update", before: record("web-vm", content: from), after: record("web-vm", content: "192.0.2.9"))) }
      expect(dns.("192.0.2.1")).not_to eq(dns.("192.0.2.2"))
    end

    it "is bound to for each disk by its file or label, and each card" do
      path = "volumes/web/data.vmdk"
      base = grown(volumes: [ path ])
      by_hand = base.deep_dup.tap { _1["change"]["before"]["disk"][1]["io_share_count"] = 500 }
      card = base.deep_dup.tap { _1["change"]["before"]["network_interface"][0]["network_id"] = "net-2" }
      gone = base.deep_dup.tap { _1["change"]["before"]["disk"].pop }
      expect([ base, by_hand, card, gone ].map { print(_1) }.uniq.size).to eq(4)
      expect(described_class.new({}).send(:changed_from, by_hand)).to eq([ [ [ "disk", "disk0", "size" ], 20 ], [ [ "disk", path, "io_share_count" ], 500 ] ])
    end

    it "leaves out what only reports on it, inside a map too" do
      path = ->(was) { grown(vmx_path: was).tap { _1["change"]["after"]["vmx_path"] = "x" } }
      expect(print(path.("a"))).to eq(print(path.("b")))
      dns = ->(note) { planned("module.web.cloudflare_record.this[0]", "update", before: record("web-vm", metadata: { "note" => note }), after: record("shop-vm", metadata: { "note" => "x" })) }
      expect(print(dns.("a"))).to eq(print(dns.("b")))
      group = ->(was) { planned("module.web.vsphere_host_port_group.this", "update", before: { "name" => "a", "computed_policy" => { "allow_promiscuous" => was } }, after: { "name" => "b", "computed_policy" => { "allow_promiscuous" => "x" } }) }
      expect(print(group.("true"))).not_to eq(print(group.("false")))
    end

    it "is bound to for each of several roots" do
      roots = ->(**was) { Runs::CombinedPlan.new("host" => plan_of(grown), "shop" => plan_of(grown(**was))) }
      expect(roots.(memory: 2048).fingerprint).not_to eq(roots.().fingerprint)
      expect(roots.(memory: 2048).approved_as?(roots.().fingerprint)).to be(false)
      expect(roots.(memory: 2048).fingerprint(whole: true)).to eq(roots.().fingerprint(whole: true)) # what one from before was
    end

    it "keeps VMware Tools' state when the VM is powered off: without Tools its power is cut" do
      tools = ->(state, **was) { grown(vmware_tools_status: state, **was).tap { _1["change"]["after"]["vmware_tools_status"] = state } }
      expect(print(tools.("guestToolsRunning"))).to eq(print(tools.("guestToolsNotRunning")))
      expect(print(tools.("guestToolsRunning", cpus: 1))).not_to eq(print(tools.("guestToolsNotRunning", cpus: 1)))
      restart = ->(state) { tools.(state).tap { _1["change"]["after"]["reboot_required"] = true } }
      expect(print(restart.("guestToolsRunning"))).not_to eq(print(restart.("guestToolsNotRunning")))
    end
  end

  # A change planned or approved before the reported settings were left out has the fingerprint of the time.
  describe "one from before" do
    def plan(version, cpus: 2) = plan_of(planned("module.web.vsphere_virtual_machine.this", "update", before: old_vm("web", cpus: 1, change_version: version), after: old_vm("web", cpus:, change_version: version)))

    def then_print(plan)
      changes = plan.resource_changes.map { [ _1["address"], _1["deposed"], _1["index"], _1["change"]["actions"], *_1["change"].values_at("after", "after_unknown", "after_sensitive") ].to_json }
      OpenSSL::HMAC.hexdigest("SHA256", described_class.fingerprint_key, [ changes.sort, [] ].to_json)
    end

    it "holds for exactly the plan it was for, and for nothing less" do
      old = then_print(plan("a"))
      expect(old).not_to eq(plan("a").fingerprint)
      expect([ plan("a"), plan("b"), plan("a", cpus: 4) ].map { _1.approved_as?(old) }).to eq([ true, false, false ])
      expect([ plan("a"), plan("b"), plan("a", cpus: 4) ].map { _1.approved_as?(plan("a").fingerprint) }).to eq([ true, true, false ])
      expect(plan("a").approved_as?(nil)).to be(false)
    end

    it "holds the same for several roots, and for a tunnel's" do
      roots = ->(version, cpus: 2) { Runs::CombinedPlan.new("host" => plan("x"), "shop" => plan(version, cpus:)) }
      tunnel = ->(version, cpus: 2) { Runs::TunnelWork::TunnelPlan.for(Runs::ServicesPlan.for("x", "y", ""), plan(version, cpus:)) }
      [ [ roots, roots.("a").fingerprint(whole: true) ], [ tunnel, tunnel.("a").whole ] ].each do |made, old|
        expect([ made.("a"), made.("b"), made.("a", cpus: 4) ].map { _1.approved_as?(old) }).to eq([ true, false, false ])
        expect([ made.("a"), made.("b"), made.("a", cpus: 4) ].map { _1.approved_as?(made.("a").fingerprint) }).to eq([ true, true, false ])
      end
    end
  end
end
