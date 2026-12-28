require "rails_helper"

# What refuses a move between rails, and what it writes (RAILS-MOVE).
RSpec.describe RailMoveRequest do
  let(:operator) { create(:operator) }
  let!(:shop) { rail_move_tenant! }
  let(:web) { Instance.current.find_by!(name: "web-1") }
  let(:db) { Instance.current.find_by!(name: "db-1") }

  def form(instance = web, rail = "private", **) = described_class.new(instance: instance.reload, rail:, **)

  def state = ChangeRequest.tenant_access_state("shop").deep_dup

  def main!(**more) = rules_on_main!(shop, **state.symbolize_keys.slice(:vms, :rules, :egress, :openings), **more)

  it "isn't offered to an instance of a tenant with one rail, or of none" do
    old = new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9")
    expect(form(on_rail!(old, "pay-1", nil))).to have_attributes(offered?: false)
    expect(form(Instance.create!(tenant: "legacy/fleet", name: "old-1", address: "module.old-1", in_git: true, in_state: true, network: "public", observed_at: Time.current))).to have_attributes(offered?: false)
    expect(form).to have_attributes(offered?: true, from: have_attributes(posture: "protected"))
  end

  it "is refused while the instance can't move at all" do
    expect(form.blocked).to be_nil
    { { power_state: "off" } => "web-1 is powered off: start it first, since the move waits for its new address.", { file_values: nil } => /is hand-written: convert it/,
      { rail: nil } => "The console doesn't know yet which rail web-1 is on: refresh it first.", { in_state: false } => /isn't created yet/ }.each do |values, message|
      had = web.attributes.slice(*values.keys.map(&:to_s))
      web.update!(values)
      expect(form.blocked.message).to match(message)
      web.update!(had)
    end
    allow(MoveRequest).to receive(:console_vm?).and_return(true)
    expect(form.blocked.message).to eq("web-1 runs the console's worker, which a move would cut off.")
  end

  it "is refused while a change of its tenant, or of the firewall, is open" do
    other = RailMoveRequest.new(instance: db, rail: "protected").submit!(actor: operator)
    expect(form.blocked).to have_attributes(message: "Change ##{other.id} is open on shop: finish it first.", target: other)
    expect(form.submit!(actor: operator)).to be_nil
    expect(described_class.new(instance: db.reload, rail: "protected", change: other).blocked).to be_nil # not by itself
    other.update_columns(state: "rejected")
    RootHold.take!(other, [ "network" ])
    expect(form.blocked.target).to eq(other)
  end

  it "is refused with a port open to the internet, or a rule that the rail doesn't take" do
    rule = ->(from, **more) { { "id" => "r000001", "from" => from, "protocol" => "TCP", "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "https" } ], **more.stringify_keys } }
    allow(ChangeRequest).to receive(:tenant_access_state).and_return(state.merge("rules" => [ rule.("internet") ]))
    expect(form.blocked).to have_attributes(message: "web-1 has a port open to the internet: close it first.", target: [ :access, "shop" ])
    allow(AccessPosture).to receive(:refused).with("private", anything).and_return([ rule.("tenant", source: "platform") ])
    allow(ChangeRequest).to receive(:tenant_access_state).and_return(state)
    expect(form.rail_blocked.message).to eq("shop's private rail takes nothing from tenant platform: take web-1 out of that rule first.")
  end

  it "picks the first rail with room, and names one that it doesn't have" do
    expect(form(web, nil).to.posture).to eq("public")
    shop.write_rail!(shop.rail_for("public"), state: "creating")
    expect(form(web, nil)).to have_attributes(to: have_attributes(posture: "private"), targets: include(have_attributes(reason: "not ready")))
    expect(form(web, "protected").rail_blocked.message).to eq("Choose which of shop's rails web-1 goes onto.") # where it is
    expect(form(web, "elsewhere").rail_blocked).to be_present
  end

  it "writes the instance's file and the rules as they are once it has moved, and keeps what is between" do
    change = form.submit!(actor: operator)
    file, rules = change.files
    expect(file["write"]).to include("rail" => "private", "name" => "web-1")
    after = rules.dig("tenant_access", "state")
    expect(after["openings"].map { _1.values_at("from", "vm", "port") }).to contain_exactly([ "shop/protected", "db-1", "postgres" ], [ "shop/protected", "web-1", "https" ])
    expect(after["vms"]["web-1"]).to include("rail" => "shop/private", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } })
    between = change.rail_move.dig("between", "shop")
    expect([ between["openings"].pluck("id"), between["vms"].keys ]).to eq([ [ "o000002" ], [ "db-1" ] ])
    expect(change.closing_rules.sole).to include("id" => "o000001", "from" => "shop/public", "vm" => "web-1", "ports" => [ "443" ], "tenant" => "shop")
    expect(change).to have_attributes(roots: %w[network shop], opens_to_it?: true, rail_from: "protected", rail_to: "private")
  end

  it "opens nothing in to one that goes to public, and leaves out the rail of a tenant's first one" do
    change = form(web, "public").submit!(actor: operator)
    expect(change).to have_attributes(opening_rules: [], opens_to_it?: false)
    expect(change.closing_rules.size).to eq(1)
    old = new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9")
    old.write_rail!(old.add_rail!("public"), state: "ready", interface_identifier: "opt10")
    edge = on_rail!(old, "edge-1", "public", ipv4: "10.28.192.18", file_values: rail_move_values("edge-1", rail: "public"))
    change.update_columns(state: "rejected")
    expect(form(edge, "protected").submit!(actor: operator).files.sole["write"]).not_to have_key("rail")
  end

  # Its services need Debian's servers, which public reaches as any website and private only by a rule (SERVICE-REACH).
  it "lets its services reach what they need from there, or says what it can't" do
    debian = ->(state, name) { ServiceReach::Row.new(key: "debian", to: "Debian", hosts: [ "deb.debian.org" ], port: "443", protocol: "TCP", aliases: [ "Debian" ], needs: [], state:, alias_name: name, target: nil, note: nil) }
    allow_any_instance_of(ServiceReach).to receive_messages(adding: [ debian.(:missing, "Debian") ], open: [ debian.(:missing, "Debian") ], required?: true, # rubocop:disable RSpec/AnyInstance
                                                           change_parts: [ [ { "tenant_access" => { "tenant" => "shop", "state" => state.merge("egress" => [ { "id" => "e000009", "alias" => "Debian", "ports" => "443", "protocol" => "TCP", "rail" => "shop/private" } ]) } } ],
                                                                           { "rules" => [ { "id" => "e000009", "to" => "Debian", "tenant" => "shop", "rail" => "private", "alias" => "Debian", "ports" => "443", "protocol" => "TCP" } ] } ])
    asked = form
    expect(asked.opens).to include("Private can reach Debian on 443, which its services need.")
    expect(asked.unreached).to be_empty
    change = asked.submit!(actor: operator)
    expect(change.opening_rules.pluck("id")).to include("e000009")
    expect(change.files.last.dig("tenant_access", "state", "egress").sole).to include("alias" => "Debian")
    allow_any_instance_of(ServiceReach).to receive_messages(adding: [], change_parts: [ [], nil ]) # rubocop:disable RSpec/AnyInstance
    expect(form(db, "protected").unreached.map(&:to)).to eq([ "Debian" ])
  end

  it "says what stays: another tenant's rule in to it, and what other tenants let its rail reach" do
    payments = new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9")
    pay = on_rail!(payments, "pay-1", nil)
    PortExposure.create!(instance: pay, name: "api", ports: [ "8443" ], protocol: "UDP")
    rules_on_main!(payments, vms: { "pay-1" => { "host" => "pay-1.example.net", "ports" => { "api" => { "ports" => [ "8443" ], "protocol" => "UDP" } } } },
                             rules: [ { "id" => "r00000a", "from" => "tenant", "source" => "shop/protected", "protocol" => "UDP", "targets" => [ { "id" => "t000001", "vm" => "pay-1", "port" => "api" } ] } ])
    main!(rules: [ { "id" => "r00000b", "from" => "tenant", "source" => "payments", "protocol" => "TCP", "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "https" } ] } ],
          egress: [ { "id" => "e000001", "alias" => "Debian", "ports" => "80", "protocol" => "TCP", "rail" => "shop/protected" } ])
    on_rail!(shop, "web-2", "protected")
    asked = form
    expect(asked.closes).to eq([ "web-1 can't reach db-1 on 5432 any more.", "web-1 can't reach Debian on 80 any more.", "web-1 can't reach pay-1 in payments on 8443 UDP any more.",
                                 "Public can't reach web-1 on 443 any more.", "Protected can't reach web-1 any more." ])
    expect(asked.keeps).to eq([ "Tenant payments still reaches it on 443." ])
    back = form(on_rail!(shop, "edge-1", "public"), "protected")
    expect(back.closes).to include("It can't open websites any more, only what a rule allows.")
    expect(back.opens).to include("edge-1 can reach db-1 on 5432.", "edge-1 can reach Debian on 80.")
  end

  it "deletes the rules file with its last rule, and says so of main" do
    Instance.current.find_by!(name: "db-1").update!(removed_at: Time.current)
    main!(vms: state["vms"].slice("web-1"), openings: state["openings"].first(1))
    change = form(web, "public").submit!(actor: operator)
    expect(change.files.last).to eq("delete" => Generated::TenantAccessFile.path_for("shop"))
    change.update_columns(state: "applied", merge_sha: "c" * 40, merged_at: Time.current)
    expect(ChangeRequest.tenant_access_state("shop")).to be_nil
    expect(ChangeRequest.moving_names("shop")).to eq([])
    change.update_columns(state: "failed", move_step: "carded")
    expect(ChangeRequest.moving_names("shop")).to eq([ "web-1" ]) # a plan leaves its row alone until it is done
  end

  it "takes no other files than its own" do
    change = form.submit!(actor: operator)
    change.files = [ change.files.first, { "delete" => "tf-config/tenants/shop/backend.tf" } ]
    expect(change).not_to be_valid
    change.files = [ { "write" => change.files.first["write"].except("rail").merge("network" => "public") } ]
    expect(change.tap(&:valid?).errors[:files]).to include("must be the instance's file, then the rules of the tenants its move changes")
    expect(ChangeRequest.new(kind: "resize", rail_move: { "to" => "public" }).tap(&:valid?).errors[:rail_move]).to be_present
  end

  it "says what went wrong when its files can't be made" do
    asked = form
    allow(asked).to receive(:files).and_raise(ArgumentError, "a rule needs an id")
    expect([ asked.submit!(actor: operator), asked.errors.full_messages ]).to eq([ nil, [ "A rule needs an id." ] ])
  end

  it "stops a request and a move onto a rail that is held" do
    shop.write_rail!(shop.rail_for("private"), held_until: Time.utc(2030, 1, 1, 12, 5))
    travel_to(Time.utc(2030, 1, 1, 12, 0)) do
      app = Instance.create!(tenant: "legacy/fleet", name: "app-1", address: "module.app-1", in_git: true, in_state: true, network: "public", dns_name: "app-1.example.net", power_state: "on", observed_at: Time.current,
                             file_values: { "name" => "app-1", "network" => "public", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" })
      expect(MoveRequest.new(instance: app, target: "shop/private").target_blocked.message).to eq("app-1 can't move onto shop's private rail: an instance left it just now. It is free again at 12:05 UTC.")
      expect(VmRequest.rail_refusal(shop, shop.rail_for("private"))).to include("is free again at 12:05 UTC")
    end
  end
end
