require "rails_helper"

# The edges of adding a rail and dropping one (RAILS-ADD-DROP).
RSpec.describe "Adding and dropping rails" do
  let(:operator) { create(:operator) }
  let(:shop) { railed_tenant!("shop", "public", "protected") }

  before { state_bucket!(actor: operator) }

  # The tenants file as main has it.
  def main_has!
    ChangeRequest.create!(root: "network", kind: "tenant", title: "x", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago, files: [ { "tenants" => { "tenant" => Tenant.networked.first.key, "step" => "assign", "entries" => Tenant.file_entries } } ], **ChangeRequest.requested_by(operator))
  end

  it "adds none when the last network of its posture goes meanwhile" do
    allow(shop).to receive(:add_rail!).and_raise(ArgumentError, "every private VLAN ID is taken")
    form = RailAddition.new(tenant: shop, posture: "private")
    expect([ form.submit!(actor: operator), form.errors.full_messages ]).to eq([ nil, [ "Every private VLAN ID is taken." ] ])
  end

  it "goes on from the change itself when that is merged and not applied" do
    change = (shop && main_has! && RailDrop.new(tenant: shop, rail: shop.rail_for("public"))).submit!(actor: operator)
    change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: Time.current)
    drop = RailDrop.new(tenant: shop.reload, rail: shop.rail_for("public"))
    expect(drop.next_step).to eq(:retry)
    expect(drop).not_to be_stopped
    expect(drop.submit!(actor: operator)).to be_nil
    expect { drop.advance!(actor: operator) }.to raise_error(ArgumentError, "change ##{change.id} is merged but not applied: Plan again it")
  end

  it "says each step that its last change takes, the tenant's root first" do
    change = ChangeRequest.new(kind: "tenant", root: "network", files: [ { "tenants" => { "tenant" => "shop", "step" => "remove", "rail" => "shop/public", "entries" => [] } } ])
    expect(ChangeSteps.new(change).send(:kind_plan)).to eq(%w[prepare_tenant delete_firewall_network delete_host_network])
  end

  it "writes a rail on its way out as main has it, whatever change writes the file" do
    old = new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9")
    old.write_rail!(old.add_rail!("public"), state: "ready", interface_identifier: "opt10")
    main_has!
    old.reload.all_rails.each { |rail| rail.update!(state: "deleting") if rail.long_key? }
    said = -> { Tenant.file_entries.to_h { [ _1["name"], _1["interface"] ] } }
    expect(said.call).to eq("t_payments" => "opt9", "t_payments_public" => "opt10") # its rules are there until its drop is merged
    old.reload.rail_for("public").update!(state: "ready")
    old.bare_rail.update!(state: "deleting")
    ChangeRequest.last.tap { |main| main.files.first["tenants"]["entries"].find { _1["name"] == "t_payments" }["interface"] = nil }.save!(validate: false)
    expect(said.call).to eq("t_payments" => nil, "t_payments_public" => "opt10")
    ChangeRequest.last.tap { |main| main.files.first["tenants"]["entries"].reject! { _1["name"] == "t_payments" } }.save!(validate: false)
    expect(said.call).to eq("t_payments_public" => "opt10")
  end

  it "names no rail in the file of an instance that goes onto the first one" do
    old = new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9")
    old.write_rail!(old.add_rail!("public"), state: "ready", interface_identifier: "opt10")
    app = Instance.create!(tenant: "legacy/fleet", name: "app-1", address: "module.app-1", in_git: true, in_state: true, network: "public", dns_name: "app-1.example.net", power_state: "on", observed_at: Time.current,
                           file_values: { "name" => "app-1", "network" => "public", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" })
    onto = ->(rail) { MoveRequest.new(instance: app, target: rail).target_values.slice("network", "rail") }
    expect(onto.("payments")).to eq("network" => "tenant")
    expect(onto.("payments/public")).to eq("network" => "tenant", "rail" => "public")
  end

  it "keeps the posture, the place and the words of a tenant's first rail, which nothing names" do
    old = new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9")
    web = on_rail!(old, "web-1", nil)
    old.add_rail!("public")
    old.reload
    expect([ old.posture, old.rail_of(web).posture, old.held_by ]).to eq([ "protected", "protected", { "protected" => [ "web-1" ] } ])
    expect([ old.posture_of("payments"), old.posture_of(nil), old.posture_of("payments/public") ]).to eq(%w[protected protected public])
    expect([ TenantRail.label("payments"), TenantRail.label("payments/public") ]).to eq([ "payments, protected", "payments, public" ])
    expect(TenantRail.by_key("payments").posture).to eq("protected")
    expect(old.root_rails).to eq(rails: %w[public], first: true)
    old.forget_rail!(old.rail_for("public"))
    expect(old.reload).to have_attributes(railed: false, root_rails: {}, interface_identifier: "opt9", state: "ready")
  end

  # What an instance whose rail isn't known may be on is never dropped (review of RAILS-ADD-DROP).
  describe "while an instance's rail isn't known" do
    let(:old) do
      new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9").tap { |tenant| tenant.write_rail!(tenant.add_rail!("public"), state: "ready", interface_identifier: "opt10") }.reload
    end

    def refused(tenant, posture = "public") = RailDrop.new(tenant:, rail: tenant.reload.rail_for(posture)).in_use&.what

    def merged!(kind, name, at:, **more)
      ChangeRequest.create!(root: "payments", kind:, title: "x", state: "applied", merge_sha: "d" * 40, merged_at: at, files: [ { "write" => { "name" => name, "network" => "tenant", "rail" => "public", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "image_ovf" => "/rails/storage/images/debian12.ova", "disk_label" => "disk0" } } ], **ChangeRequest.requested_by(operator), **more)
    end

    it "refuses either rail, whichever way it isn't known" do
      shop && old && main_has!
      expect(refused(shop)).to be_nil
      app = on_rail!(shop, "app-1", nil)
      expect([ refused(shop), refused(shop, "protected") ]).to all(eq("Name the rail of app-1 in its file, or retire it, first"))
      app.update_columns(observed_at: nil)
      expect(refused(shop)).to eq("Refresh its instances first: app-1 may be on it") # no plan looked yet
      expect(refused(old)).to be_nil
      web = on_rail!(old, "web-1", nil)
      expect(refused(old)).to be_nil # on the one that its file doesn't name
      web.update!(network: nil)
      expect(refused(old)).to eq("Name the rail of web-1 in its file, or retire it, first")
    end

    it "clears one that main never had all the same, since nothing is on it" do
      shop && main_has!
      on_rail!(shop, "app-1", nil)
      rail = shop.reload.add_rail!("private")
      expect(RailDrop.new(tenant: shop.reload, rail: shop.rail_for(rail.posture)).submit!(actor: operator)).to eq(:cleared)
      expect(shop.reload.postures).to eq(%w[public protected])
    end

    it "waits for a plan to list what was requested or moved there" do
      old && main_has!
      expect(refused(old)).to be_nil
      merged!("request", "edge-1", at: 5.minutes.ago)
      expect(refused(old)).to eq("Refresh its instances first: edge-1 may be on it")
      Run.create!(job_type: "plan", root: "payments", state: "succeeded", started_at: 6.minutes.ago, finished_at: 4.minutes.ago, parameters: { root: "payments" }, **Run.starter_columns(operator))
      expect(refused(old)).to eq("Refresh its instances first: edge-1 may be on it") # it began before the merge
      Run.last.update_columns(started_at: 3.minutes.ago)
      expect(refused(old)).to be_nil
    end
  end
end
