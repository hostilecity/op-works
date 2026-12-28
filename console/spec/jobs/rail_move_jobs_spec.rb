require "rails_helper"

# An instance's move to another rail of its tenant (RAILS-MOVE, ADR 0026 section 9), end to end with stand-ins for git, Terraform,
# GitHub and vSphere: one approval, two roots, and each step's plan held to what the approval lists. web-1 goes from protected to
# private: what let public in to it closes first, and what lets protected in opens last.
RSpec.describe "Moving an instance between rails" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:guest) { instance_double(VsphereGuestinfo, reboot: true, dhcp: true) }
  let(:addresses) { [ "10.27.192.2", nil, "10.29.192.3" ] }
  let!(:shop) { rail_move_tenant! }
  let(:web) { Instance.current.find_by!(name: "web-1") }
  let(:clock) { { now: 0.0, waited: [] } }
  let(:access) { "tf-config/projects/network/access_tenant_shop.tf" }

  def show(root, nth, plan) = fake.join("show_#{root}_#{nth}.json").write(plan.to_json)

  def shows_reset = Dir.glob(fake.join("{shows_*,show_*}")).each { File.delete(_1) }

  def new_opening(change) = change.opening_rules.sole["id"]

  def closes = rail_plan(*opening_changes("o000001", shop.rail_for("public"), "delete"))

  def opens(change) = rail_plan(*opening_changes(new_opening(change), shop.rail_for("protected"), "create"))

  # The first plan of the network project: the aliases stay, since the new opening uses them too.
  def both(change)
    old, new = opening_changes("o000001", shop.rail_for("public"), "delete"), opening_changes(new_opening(change), shop.rail_for("protected"), "create")
    rail_plan(old.first, new.first, *old.drop(1).map { _1.deep_dup.tap { |kept| kept["change"].merge!("actions" => %w[no-op], "after" => kept["change"]["before"]) } })
  end

  def propose(change)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").where("parameters->>'change_request' = ?", change.id.to_s).order(:id).last.id)
    change.reload
  end

  def asked(to = "private") = RailMoveRequest.new(instance: web, rail: to).submit!(actor: operator)

  def proposed
    change = asked
    show("network", 1, both(change))
    show("shop", 1, card_plan)
    propose(change).tap { shows_reset }
  end

  # The plans of an apply that goes through: as approved, then a step each.
  def apply_plans(change)
    { "network" => [ both(change), closes, opens(change) ], "shop" => [ card_plan, card_plan, record_plan ] }.each { |root, plans| plans.each.with_index(1) { |plan, nth| show(root, nth, plan) } }
  end

  def run(change)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  def approve(change)
    stub_ci(ci_passed, branch: change.branch)
    answer("head", merge_sha)
    change.file_operations.each { |_, file| fake.join("files", file.path).tap { |path| FileUtils.mkdir_p(path.dirname) }.write(file.content) }
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
    change
  end

  def resume(change, network: [], shop: [])
    shows_reset
    { "network" => network, "shop" => shop }.each { |root, plans| plans.each.with_index(1) { |plan, nth| show(root, nth, plan) } }
    expect(change.resume!(actor: operator)).to be(true)
    run(change)
  end

  def seen(nth) = fake.join("seen_network_#{nth}").read

  before do
    state_bucket!(actor: operator)
    Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
    fake.join("terraform").write(fake.join("terraform").read.sub(%{show) cat "#{fake}/plan.json" ;;}, <<~SH.chomp)
      show) b=$(basename "$PWD"); n=$(( $(cat "#{fake}/shows_$b" 2>/dev/null || echo 0) + 1 )); echo "$n" > "#{fake}/shows_$b"
            [ -f access_tenant_shop.tf ] && cp access_tenant_shop.tf "#{fake}/seen_${b}_$n"
            if [ -f "#{fake}/show_${b}_$n.json" ]; then cat "#{fake}/show_${b}_$n.json"; else echo "no plan $n for $b" >&2; exit 1; fi ;;
    SH
                               .sub(%{apply) [ -f "#{fake}/apply_fails" ] && exit 1;}, %{apply) [ -f "#{fake}/apply_fails_$(basename "$PWD")" ] && exit 1;}))
    fake.join("git").write(fake.join("git").read.sub("  push)", "  log) true ;;\n  push)"))
    [ "tf-config/projects/network", "tf-config/tenants/shop" ].each { FileUtils.mkdir_p(fake.join("files", _1)) }
    fake.join("files", access).write(FILE_OF.call(ChangeRequest.tenant_access_state("shop")))
    fake.join("files/tf-config/tenants/shop/instance_web-1.tf").write(Generated::InstanceFile.new(tenant: "shop", **rail_move_values.symbolize_keys).content)
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/x/y/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, %r{/pulls/42/merge}).to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:patch, %r{/pulls/42}).to_return(status: 200, body: "{}", headers: { "Content-Type" => "application/json" })
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    allow(guest).to receive(:ipv4) { addresses.size > 1 ? addresses.shift : addresses.first }
    allow_any_instance_of(Runs::ApplyJob).to receive(:monotonic) { clock[:now] } # rubocop:disable RSpec/AnyInstance
    allow_any_instance_of(Runs::ApplyJob).to receive(:pause) { |_, seconds| (clock[:waited] << seconds) && clock[:now] += seconds } # rubocop:disable RSpec/AnyInstance
  end

  FILE_OF = ->(state) { Generated::TenantAccessFile.new(tenant: "shop", state:).content } # rubocop:disable Lint/ConstantDefinitionInBlock, RSpec/LeakyConstantDeclaration

  it "closes first, moves the card, and opens last, once no old address can be left" do
    change = proposed
    expect(change).to have_attributes(state: "waiting_for_approval", failure: nil, title: "Move web-1 to the private rail", roots: %w[network shop])
    expect(change.files.first["write"]).to include("rail" => "private", "mac_address" => "00:50:56:01:02:03")
    apply_plans(approve(change))
    expect(run(change)).to have_attributes(state: "applied", move_step: "done", failure: nil)

    before, closing, opening = (1..3).map { seen(_1) }
    expect(closing).not_to include("o000001", new_opening(change))
    expect(closing).to include("o000002") # another instance's stays
    expect(opening).to eq(before).and include(new_opening(change)).and(satisfy { !_1.include?("o000001") })
    applied = tool_calls("terraform", "apply").map { File.basename(_1["dir"]) }
    expect(applied).to eq(%w[network shop shop network])
    expect(guest).to have_received(:reboot).once
    expect(clock[:waited].sum).to be_between(10.minutes - 5, 10.minutes + 20)
    expect(web.reload).to have_attributes(rail: "private", ipv4: "10.29.192.3", tenant: "shop")
    expect(shop.reload.rail_for("protected")).to be_held
    expect(shop.rail_for("private")).not_to be_held
    expect(RootHold.count).to eq(0)
    expect(ChangeRequest.tenant_access_state("shop")["vms"]["web-1"]["rail"]).to eq("shop/private")
    expect(Run.where(job_type: "plan", root: "shop")).to exist
  end

  it "records each step, and once more from where it stopped", :records_steps do
    change = approve(proposed)
    apply_plans(change)
    fake.join("apply_fails_shop").write("")
    run(change)
    expect(steps_of(change)).to eq([ "final_checks done", "close_rules done", "move_card running" ])
    said = ->(change) { ChangeSteps.new(change.reload).to_a.map { |step| [ step.label, step.state ] } }
    expect(said.(change)).to eq([ [ "Final checks", :done ], [ "Close what no longer holds", :done ], [ "Move it to the private rail", :failed ], [ "Restart web-1", :next ], [ "Get its new address", :next ], [ "Update its DNS name", :next ], [ "Open what is new", :next ] ])
    fake.join("apply_fails_shop").delete
    resume(change, network: [ opens(change) ], shop: [ card_plan, record_plan ])
    expect(steps_of(change)).to eq([ "final_checks done", "move_card done", "restart_instance done", "new_address done", "dns_name done", "open_rules done" ])
    expect(said.(change).map(&:last).uniq).to eq([ :done ])
  end

  it "restarts its containers after it, when it has Docker", :records_steps do
    InstanceService.create!(tenant: "shop", name: "web-1", state: "generated", services: { "docker" => {} }, commit_sha: main_sha, synced_at: Time.current)
    allow_any_instance_of(ServiceReach).to receive_messages(change_parts: [ [], nil ], adding: [], open: []) # rubocop:disable RSpec/AnyInstance
    apply_plans(approve(change = proposed))
    expect(run(change)).to have_attributes(state: "applied", failure: nil)
    expect(Run.where(job_type: "services_restart").last.parameters).to include("instance" => "web-1", "tenant" => "shop")
    expect(steps_of(change).last).to start_with("restart_containers")
    expect(ChangeSteps.new(change).to_a.last.name).to eq("restart_containers")
  end

  it "isn't merged when OPNsense has lost an alias that its services need" do
    change = approve(proposed)
    change.update_columns(rail_move: change.rail_move.merge("opening" => change.opening_rules + [ { "id" => "e000009", "to" => "Debian", "tenant" => "shop", "rail" => "private", "alias" => "Debian", "ports" => "443", "protocol" => "TCP" } ]))
    allow_any_instance_of(Integrations::OpnsenseAliases).to receive(:rows).and_return([]) # rubocop:disable RSpec/AnyInstance
    expect(run(change)).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: include("OPNsense has no alias Debian any more"))
    allow_any_instance_of(Runs::ApplyJob).to receive(:refuse_lost_aliases!).and_raise(Runs::Failure.new("interrupted", "the worker stopped")) # rubocop:disable RSpec/AnyInstance
    expect(run(approve(change))).to have_attributes(state: "failed", merge_sha: nil)
  end

  it "takes nothing new on the rail it left for ten minutes" do
    apply_plans(approve(change = proposed))
    run(change)
    target = RailMoveRequest.new(instance: Instance.current.find_by!(name: "db-1"), rail: "protected")
    expect(target.rail_blocked.message).to match(/protected rail can't take db-1: free again at \d\d:\d\d UTC\.\z/)
    travel(11.minutes) { expect(RailMoveRequest.new(instance: Instance.current.find_by!(name: "db-1"), rail: "protected").rail_blocked).to be_nil }
  end

  it "needs no network change, and no wait, when nothing closes or opens" do
    rules_on_main!(shop)
    PortExposure.delete_all
    fake.join("files", access).delete
    change = asked
    show("network", 1, rail_plan)
    show("shop", 1, card_plan)
    expect(propose(change)).to have_attributes(state: "waiting_for_approval", failure: nil)
    shows_reset
    { "network" => [ rail_plan ], "shop" => [ card_plan, card_plan, record_plan ] }.each { |root, plans| plans.each.with_index(1) { |plan, nth| show(root, nth, plan) } }
    expect(run(approve(change))).to have_attributes(state: "applied", failure: nil)
    expect(clock[:waited].sum).to be < 60
    expect(tool_calls("terraform", "apply").map { File.basename(_1["dir"]) }).to eq(%w[shop shop])
  end

  describe "refuses, before anything is approved," do
    def refused(network: nil, shop: card_plan)
      shows_reset
      change = asked
      show("network", 1, network || both(change))
      show("shop", 1, shop)
      propose(change)
      expect(change.state).to eq("failed")
      change.failure
    end

    it "a plan that does more than move the card" do
      expect(refused(shop: card_plan(sized: 4))).to include("would change module.web-1.vsphere_virtual_machine.this's num_cpus")
      expect(refused(shop: card_plan(extra: [ rail_change("module.db-1.vsphere_virtual_machine.this", %w[delete], before: { "name" => "db-1" }) ]))).to include("would delete module.db-1.vsphere_virtual_machine.this")
      expect(refused(shop: rail_plan)).to include("would leave its network card as it is")
    end

    it "a rule that the approval doesn't list, and one that is left out" do
      other = opening_changes("o000002", shop.rail_for("protected"), "delete").first
      expect(refused(network: rail_plan(*opening_changes("o000001", shop.rail_for("public"), "delete"), other))).to include(%(openings["o000002"]))
      expect(refused(network: closes)).to match(/would leave module\.access_tenant_shop\.opnsense_firewall_filter\.openings\["o\h{6}"\] out/)
    end

    it "a file that isn't as it was" do
      fake.join("files/tf-config/tenants/shop/instance_web-1.tf").delete
      expect(refused).to eq("tf-config/tenants/shop/instance_web-1.tf isn't as the move expects on main (created): nothing was pushed")
    end

    it "a rail that is being dropped by then" do
      change = asked
      shop.write_rail!(shop.rail_for("private"), state: "deleting")
      expect(propose(change)).to have_attributes(state: "failed", failure: "shop's private rail can't take web-1: being dropped: nothing was changed")
    end

    it "a record that others may keep for longer than it waits" do
      expect(refused(shop: card_plan(ttl: 3600))).to include("move an instance whose DNS record still lives 60 minutes (apply main first)")
      expect(refused(shop: card_plan(ttl: 600))).to include("still lives 10 minutes")
    end
  end

  describe "stopped at a step, it goes on from there:" do
    def stopped(change = proposed)
      apply_plans(approve(change))
      yield
      run(change)
      expect(change).to have_attributes(state: "failed", resume?: true)
      expect(RootHold.pluck(:root)).to match_array(%w[tf-config/projects/network tf-config/tenants/shop])
      change
    end

    it "the closing" do
      change = stopped { fake.join("apply_fails_network").write("") }
      expect(change.move_step).to be_nil
      fake.join("apply_fails_network").delete
      expect(resume(change, network: [ closes, opens(change) ], shop: [ card_plan, record_plan ])).to have_attributes(state: "applied", failure: nil)
    end

    it "never opening anything with what it closes, nor closing with what it opens" do
      change = stopped { show("network", 2, both(ChangeRequest.find_by!(kind: "rail_move"))) }
      expect(change).to have_attributes(move_step: nil, failure: include(%(create module.access_tenant_shop.opnsense_firewall_filter.openings["#{new_opening(change)}"])))
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(resume(change, network: [ closes, both(change) ], shop: [ card_plan, record_plan ])).to have_attributes(state: "failed", move_step: "dns", failure: include(%(delete module.access_tenant_shop.opnsense_firewall_filter.openings["o000001"])))
      expect(tool_calls("terraform", "apply").map { File.basename(_1["dir"]) }).to eq(%w[network shop shop])
    end

    it "the card" do
      change = stopped { fake.join("apply_fails_shop").write("") }
      expect(change.move_step).to eq("closed")
      expect(tool_calls("terraform", "apply").map { File.basename(_1["dir"]) }).to eq(%w[network shop])
      fake.join("apply_fails_shop").delete
      expect(resume(change, network: [ opens(change) ], shop: [ card_plan, record_plan ])).to have_attributes(state: "applied", failure: nil)
    end

    it "the address, without another restart" do
      addresses.replace([ "10.27.192.2" ])
      change = stopped { nil }
      expect(change).to have_attributes(move_step: "restarted", failure: include("has no address on 10.29.192.0/28 after 15 minutes"))
      addresses.replace([ "10.29.192.4" ])
      expect(resume(change, network: [ opens(change) ], shop: [ record_plan(content: "10.29.192.4") ])).to have_attributes(state: "applied", failure: nil)
      expect(guest).to have_received(:reboot).once
      expect(web.reload.ipv4).to eq("10.29.192.4")
    end

    it "the address, which no other instance may have, first read or read again" do
      other = on_rail!(shop, "db-2", "private", ipv4: "10.29.192.3")
      change = stopped { nil }
      expect(change).to have_attributes(move_step: "restarted", failure: "web-1 reports 10.29.192.3, which db-2 has: nothing more was changed; see which of them really has it, refresh, then resume")
      expect(change.rail_move).not_to have_key("new_address")
      other.update!(ipv4: "10.29.192.5")
      expect(resume(change, shop: [ record_plan(ttl: 60) ])).to have_attributes(state: "failed", move_step: "addressed")
      addresses.replace([ "10.29.192.2" ]) # db-1's
      expect(resume(change, network: [ opens(change) ], shop: [ record_plan(content: "10.29.192.2") ])).to have_attributes(state: "failed", move_step: "addressed", failure: include("reports 10.29.192.2, which db-1 has"))
      expect(change.rail_move["new_address"]).to eq("10.29.192.3")
      expect(tool_calls("terraform", "apply").map { File.basename(_1["dir"]) }).to eq(%w[network shop])
    end

    it "the opening, after its record and the whole ten minutes again when it has another address by then" do
      change = stopped { show("network", 3, rail_plan(*opening_changes("o0000ff", shop.rail_for("public"), "create"))) }
      expect(change.move_step).to eq("dns")
      travel(20.minutes)
      clock[:waited].clear
      addresses.replace([ "10.29.192.2" ])
      expect(resume(change)).to have_attributes(state: "failed", move_step: "dns", failure: include("which db-1 has"))
      addresses.replace([ nil ])
      expect(resume(change)).to have_attributes(state: "failed", move_step: "dns", failure: "web-1 has no address on its new rail now: nothing more was changed; resume once it has")
      allow(guest).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "down")
      expect(resume(change)).to have_attributes(state: "failed", move_step: "dns", failure: include("couldn't read web-1 over the vSphere API"))
      expect(clock[:waited]).to be_empty
      allow(guest).to receive(:ipv4).and_return("10.29.192.6")
      done = resume(change, network: [ opens(change) ], shop: [ record_plan(content: "10.29.192.6") ])
      expect(done).to have_attributes(state: "applied", failure: nil)
      expect(clock[:waited].sum).to be_between(10.minutes - 5, 10.minutes + 5)
      expect(tool_calls("terraform", "apply").last(2).map { File.basename(_1["dir"]) }).to eq(%w[shop network])
      expect(web.reload.ipv4).to eq("10.29.192.6")
    end

    it "the record, which may change nothing but its address" do
      change = stopped { show("shop", 3, record_plan(ttl: 60)) }
      expect(change).to have_attributes(move_step: "addressed", failure: include("the plan for web-1's DNS record also changes"))
      expect(resume(change, network: [ opens(change) ], shop: [ record_plan ])).to have_attributes(state: "applied", failure: nil)
      expect(web.reload.ipv4).to eq("10.29.192.3")
    end

    it "the record, when Terraform still has the old address and so plans nothing, or would write another" do
      old = { "address" => "module.web-1.cloudflare_record.this[0]", "mode" => "managed", "type" => "cloudflare_record", "values" => { "content" => "10.27.192.2", "ttl" => 300 } }
      change = stopped { show("shop", 3, rail_plan(resources: [ old ])) }
      expect(change).to have_attributes(move_step: "addressed", failure: "web-1 has 10.29.192.3, but its DNS record would say 10.27.192.2: nothing more was changed; resume once vSphere reports the new address")
      expect(change.rail_move).not_to have_key("dns_at")
      expect(change).to have_attributes(plan_again?: false)
      expect(change.plan_again!(actor: operator)).to be(false)
      expect(change.reload.state).to eq("failed") # Resume is its one way on
      expect(tool_calls("terraform", "apply").map { File.basename(_1["dir"]) }).to eq(%w[network shop])
      expect(resume(change, shop: [ record_plan(content: "10.29.192.9") ])).to have_attributes(state: "failed", move_step: "addressed", failure: include("would say 10.29.192.9"))
      expect(tool_calls("terraform", "apply").size).to eq(2)
      done = rail_plan(resources: [ old.deep_merge("values" => { "content" => "10.29.192.9" }) ])
      addresses.replace([ "10.29.192.9" ]) # DHCP gave it another meanwhile
      expect(resume(change, network: [ opens(change) ], shop: [ done ])).to have_attributes(state: "applied", failure: nil)
      expect(web.reload.ipv4).to eq("10.29.192.9")
    end

    it "the opening, which waits only for what is left of the ten minutes" do
      change = stopped { show("network", 3, rail_plan(*opening_changes("o0000ff", shop.rail_for("public"), "create"))) }
      expect(change).to have_attributes(move_step: "dns", failure: include(%(openings["o0000ff"]), "Put the network rules back as main has them (tf-config/bin/tf network), then Resume"))
      expect(web.reload.rail).to eq("protected") # not recorded before it is done
      clock[:waited].clear
      travel(8.minutes)
      expect(resume(change, network: [ opens(change) ])).to have_attributes(state: "applied", failure: nil)
      expect(clock[:waited].sum).to be_between(100, 125)
      expect(web.reload).to have_attributes(rail: "private", ipv4: "10.29.192.3")
    end
  end

  it "isn't merged when the rail fills up while it waits for the tests" do
    change = approve(proposed)
    allow_any_instance_of(Runs::ApplyJob).to receive(:await_checks!) { 12.times { |i| on_rail!(shop, "x-#{i}", "private") } } # rubocop:disable RSpec/AnyInstance
    expect(run(change)).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: include("can't take web-1: full"))
  end

  it "isn't merged once the rail is full" do
    change = approve(proposed)
    12.times { |i| on_rail!(shop, "x-#{i}", "private") }
    expect(run(change)).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: include("private rail can't take web-1: full: nothing was merged"))
  end
end
