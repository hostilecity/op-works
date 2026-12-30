require "rails_helper"

# Maintenance and a rename together (INSTANCE-MAINTENANCE, INSTANCE-RENAME), end to end with the rename's stand-ins: web-1 in
# tenant shop, with its page up on edge-1's tunnel, becomes shop-1. The tunnel's own record says web-1 until a run writes it,
# and ansible/tests/test_tunnel_maintenance.py (RenameTest) has what the role makes of the console's list then.
RSpec.describe "Maintenance and a rename" do
  include_context "a rename's runs"
  include_context "maintenance records"

  let(:edge) { Instance.find_by!(name: "edge-1") }
  let(:rename) { { "at" => match(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}Z\z/), "from" => "web-1", "to" => "shop-1" } }

  before do
    %w[old new].each do |main|
      file = fake.join("inventory_#{main}.json")
      file.write(JSON.parse(file.read).tap { |found| found["_meta"]["hostvars"]["edge-1-vm.example.net"]["cloudflare_tunnel_tunnel_name"] = "edge" }.to_json)
    end
    [ Runs::MaintenanceJob, Runs::ServiceCheckJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces.join("maintenance") })
      stub_const("#{job}::KNOWN_HOSTS", -> { workspaces.join("known_hosts_2") })
    end
    says("switched")
  end

  def says(outcome) = ansible_answers("maintenance", "edge-1-vm.example.net", message: "OP_WORKS_MAINTENANCE #{{ outcome: }.to_json}")

  # Its page up, as edge-1's record has it.
  def page_up!
    copy!(web, edge)
    found!(edge, [ "web-1" ], renamed: "")
  end

  # What each run of a play was given beside the connection.
  def given(file)
    tool_calls("ansible-playbook").select { _1["args"].first == file && _1["args"].include?("edge-1-vm.example.net") }
                                  .map { |call| call["args"].each_cons(2).filter_map { |flag, value| JSON.parse(value) if flag == "--extra-vars" && !value.start_with?("@") }.reduce({}, :merge) }
  end

  def press(turn, name) = MaintenanceRequest.new(name:, turn:).submit!(actor: operator)

  def work(run) = Runs::MaintenanceJob.perform_now(run.id).then { run.reload }

  def dns_kept!
    plans(shop: rename_plan("web-1", "shop-1", dns: %w[web-1-vm web-1-vm]), network: rename_rules_plan("web-1", "shop-1", dns: %w[web-1-vm.example.net web-1-vm.example.net]))
    new = JSON.parse(fake.join("inventory_new.json").read)
    hosts = new["_meta"]["hostvars"]
    hosts["web-1-vm.example.net"] = hosts.delete("shop-1-vm.example.net")
    fake.join("inventory_new.json").write(new.to_json)
    approved(proposed("shop-1", "web-1-vm"))
  end

  it "keeps the page up: the tunnel's step is given the rename and the new name, and the console never asks which is right" do
    page_up!
    expect(approved).to have_attributes(state: "applied", failure: nil)
    check, step = given("playbook.yml")
    expect(check).to eq("cloudflare_tunnel_hold" => true, "cloudflare_tunnel_maintenance" => [ "web-1" ], "cloudflare_tunnel_maintenance_answers" => {}, "cloudflare_tunnel_renamed" => []) # before the merge
    expect(step).to match("cloudflare_tunnel_hold" => true, "cloudflare_tunnel_maintenance" => [ "shop-1" ], "cloudflare_tunnel_maintenance_answers" => {}, "cloudflare_tunnel_renamed" => [ rename ])
    expect(status("shop-1")).to have_attributes(state: :on, hostnames: [ "app.example.net" ]) # from the read before it
    expect(status("web-1").state).to be_nil
    found!(edge, [ "shop-1" ], renamed: Maintenance.renamed.last["at"])
    Maintenance.read!(edge, TunnelRead.for(edge).vm["maintenance"])
    expect(status("shop-1").state).to eq(:on)
    expect(Maintenance.sole).to have_attributes(instance: web, on: true, tunnels: [ edge.id ], changed_by_label: "jane@example.com")
    expect(AuditEvent.where("action LIKE 'maintenance.%'")).to be_empty
  end

  # With both features there, a list that stays empty would turn a renamed instance's app back on.
  it "gives every run of the tunnel's role, and a switch, the renames" do
    page_up!
    approved
    expect(Maintenance.renamed).to match([ rename ])
    Runs::ServiceCheckJob.perform_now(Runs.check_services!(tenant: "ci", name: "edge-1", actor: operator).id)
    expect(given("playbook.yml").last).to include("cloudflare_tunnel_renamed" => [ rename ])
    expect(work(press("off", "shop-1").sole).state).to eq("succeeded")
    expect(given("maintenance.yml").sole).to match("maintenance_app" => "shop-1", "maintenance_turn" => "off", "maintenance_answer" => nil, "maintenance_renamed" => [ rename ])
    expect(status("shop-1").state).to eq(:off)
  end

  it "is on under the new name when the DNS name stays, though no tunnel step ran and the record says web-1" do
    page_up!
    expect(dns_kept!).to have_attributes(state: "applied", failure: nil)
    expect(given("playbook.yml")).to be_empty
    expect(status("shop-1").state).to eq(:on)
    found!(edge, [ "web-1" ], renamed: "") # and the reads after it
    Maintenance.read!(edge, TunnelRead.for(edge).vm["maintenance"])
    expect(status("shop-1")).to have_attributes(state: :on, there?: true)
    expect(Maintenance.names).to eq([ "shop-1" ])
    work(press("off", "shop-1").sole)
    expect(given("maintenance.yml").sole).to include("maintenance_app" => "shop-1", "maintenance_renamed" => [ rename ])
  end

  it "stays as it is through a Reject" do
    page_up!
    change = proposed
    change.reject!(actor: operator)
    Runs::PullCloseJob.perform_now(Run.where(job_type: "pull_close").last.id) if change.reload.rejecting?
    expect([ status.state, Maintenance.names, Maintenance.renamed ]).to eq([ :on, [ "web-1" ], [] ])
  end

  it "stays on while the rename is stopped before its records, through main's routes having the new name already, and after Try again" do
    page_up!
    answer("apply_fails_shop", "")
    change = approved
    expect(change).to have_attributes(state: "failed", rename_step: nil, merge_sha:)
    expect(status).to have_attributes(state: :on, hostnames: [ "app.example.net" ])
    InstanceService.find_by!(name: "edge-1").update!(services: tunnel_services(route("app.example.net", "shop-1"))) # a plan of ci's, of main
    expect(status).to have_attributes(state: :on, hostnames: [ "app.example.net" ])
    expect(status("shop-1").state).to be_nil
    FileUtils.rm(fake.join("apply_fails_shop"))
    addresses["shop-1"] = addresses.delete("web-1")
    # Merged already, it waits for a switch pressed meanwhile just the same.
    switch = press("on", "web-1").sole
    expect(planned_again(change)).to have_attributes(state: "applying", rename_step: nil, apply_wait: "switch")
    expect(ChangePage.new(change).progress).to eq("Waiting for web-1's maintenance to be turned on first.")
    expect(work(switch).state).to eq("succeeded")
    expect(perform(Runs::ApplyJob, change.apply_run_id, change)).to have_attributes(state: "applied", failure: nil)
    expect(status("shop-1").state).to eq(:on)
    expect(given("playbook.yml").last).to include("cloudflare_tunnel_maintenance" => [ "shop-1" ], "cloudflare_tunnel_maintenance_answers" => {}, "cloudflare_tunnel_renamed" => [ rename ])
  end

  it "stays on while the tunnel is left, can be turned off meanwhile, and Try again gives the rename" do
    page_up!
    change = approved { fails("playbook", "edge-1-vm.example.net") }
    expect(change.merge_sha).to be_nil # its check failed first: nothing was merged
    ansible_answers("playbook", "edge-1-vm.example.net")
    reached = false
    allow_any_instance_of(Runs::RenameAnsible).to receive(:update_tunnel).and_wrap_original do |original, *args, **options|
      options[:check] || reached ? original.call(*args, **options) : "it can't be reached"
    end
    change = approved(change)
    expect(change).to have_attributes(state: "applied", left_tunnels: [ %w[ci edge-1] ])
    expect(status("shop-1").state).to eq(:on)
    reached = true
    travel 1.second
    says("switched")
    expect(work(press("off", "shop-1").sole).state).to eq("succeeded")
    expect(status("shop-1").state).to eq(:off)
    expect(retried(change)).to have_attributes(state: "applied", left_tunnels: [])
    expect(given("playbook.yml").last).to include("cloudflare_tunnel_maintenance" => [], "cloudflare_tunnel_renamed" => [ rename ])
  end

  describe "the old name, on another instance since" do
    before do
      page_up!
      dns_kept!
      InstanceService.find_by!(name: "edge-1").then { _1.update!(services: tunnel_services(route("app.example.net", "shop-1"), route("new.example.net", "web-1"))) }
      travel 1.minute
    end

    it "shows nobody else's page, whatever the tunnel's record calls the first one" do
      rename_instance!("web-1", values: rename_values("web-1", "volumes" => []))
      expect([ status("web-1").state, status("shop-1").state ]).to eq([ nil, :on ])
      expect(status("web-1").turn_off?).to be(false)
      expect(Maintenance.end_for_new!("web-1")).to eq([])
      expect(status("shop-1").state).to eq(:on)
    end

    it "has its own switches and page, apart from the first one's" do
      rename_instance!("web-1", values: rename_values("web-1", "volumes" => []))
      work(press("on", "web-1").sole)
      expect([ status("web-1").state, status("shop-1").state ]).to eq(%i[on on])
      travel 1.minute
      found!(edge, %w[shop-1 web-1], renamed: Maintenance.renamed.last["at"])
      expect([ status("web-1").state, status("shop-1").state ]).to eq(%i[on on])
      expect(Maintenance.names).to eq(%w[shop-1 web-1])
      travel 1.minute
      work(press("off", "shop-1").sole)
      expect([ status("web-1").state, status("shop-1").state ]).to eq(%i[on off])
    end
  end

  # A tunnel's record takes in a rename only when it is later than the last it has (Maintenance.renamed).
  it "gives each rename a later time than the one before, though the clock was set back, one rename at a time" do
    records = lambda do |change|
      seen = []
      note = ->(*, payload) { seen << (payload[:sql].include?("hashtext('instance.rename_records')") ? :lock : (:last if payload[:sql].match?(/\ASELECT rename_facts->>'renamed_at'/))) }
      ActiveSupport::Notifications.subscribed(note, "sql.active_record") { ChangeRequest.transaction { Instance.rename_records!(change) } }
      change.update_columns(rename_step: "done", state: "applied")
      expect(seen.compact).to eq(%i[lock last])
    end
    records.(rename_change!(rename_instance!("db-1", values: rename_values("db-1", "volumes" => [])), name: "db-2"))
    first = Maintenance.renamed.sole["at"]
    travel(-1.hour)
    records.(rename_change!(rename_instance!("cache-1", values: rename_values("cache-1", "volumes" => [])), name: "cache-2"))
    expect(Maintenance.renamed.map { _1["from"] }).to eq(%w[db-1 cache-1])
    expect(Time.zone.parse(Maintenance.renamed.last["at"]) - Time.zone.parse(first)).to be_within(1e-7).of(1e-6)
    travel 3.hours
    records.(rename_change!(Instance.find_by!(name: "cache-2"), name: "cache-3"))
    expect(Time.zone.parse(Maintenance.renamed.last["at"])).to be_within(2.seconds).of(Time.current)
  end

  it "follows a chain of names, and a tunnel's instance renamed itself" do
    page_up!
    approved
    travel 1.minute
    later = InstanceNames::Rename.new(tenant: "shop", from: "shop-1", to: "store-1", at: Time.current, id: 0)
    tunnels = InstanceNames::Rename.new(tenant: "ci", from: "edge-1", to: "edge-2", at: Time.current, id: 0)
    names = InstanceNames.new.tap { |found| found.instance_variable_set(:@renames, [ *found.renames, later, tunnels ]) }
    expect(Maintenance.current_names({ "names" => %w[web-1 db-1], "renamed" => "" }, names)).to eq(%w[store-1 db-1])
    expect(Maintenance.current_names({ "names" => %w[web-1 shop-1], "renamed" => names.renames.first.at.utc.iso8601(6) }, names)).to eq(%w[web-1 store-1])
    run = switch!("on", on: edge, at: 1.hour.ago)
    expect(MaintenanceSwitch.new(run, names)).to have_attributes(app: "store-1", tunnel: "edge-2")
    expect(MaintenanceSwitch.new(switch!("on", on: edge, at: 1.minute.from_now), names)).to have_attributes(app: "web-1", tunnel: "edge-1")
  end

  it "settles a switch from before the rename that ended without knowing, under the new name" do
    Maintenance.wanted!(web)
    switch!("on", on: edge, reason: "interrupted", at: 1.hour.ago)
    approved
    expect(status("shop-1").state).to eq(:unknown)
    found!(edge, [ "web-1" ], renamed: "")
    Maintenance.read!(edge, TunnelRead.for(edge).vm["maintenance"])
    expect(status("shop-1").state).to eq(:on)
    expect(Maintenance.sole).to have_attributes(on: true, tunnels: [ edge.id ])
    expect(AuditEvent.where(action: "maintenance.turned_on").sole.target_label).to start_with("shop-1")
  end

  it "refuses a rename to a name whose page a tunnel still shows, as for a retired instance of another tenant" do
    found!(edge, [ "shop-1" ], renamed: "")
    form = RenameRequest.new(instance: web, name: "shop-1")
    expect(form).not_to be_valid
    expect(form.errors[:name]).to eq([ "shop-1 is still in maintenance on edge-1: turn it off on its Cloudflare Tunnel first" ])
  end

  describe "who goes first" do
    # Both write the tunnel's record. Whichever takes the lock they share first is seen by the other.
    it "is decided under the tunnel's tenant's lock, for a switch of another app on it too, each taking its locks in order" do
      locks = lambda do |&work|
        taken = []
        note = ->(*, payload) { payload[:sql][/pg_advisory_xact_lock\(hashtext\('root_turn:([^']+)'/, 1]&.then { taken << _1 } }
        ActiveSupport::Notifications.subscribed(note, "sql.active_record", &work)
        taken
      end
      new_tenant!("data", vlan_id: 2703, subnet: "10.27.194.0/28", root_written: true)
      rename_instance!("db-1", tenant: "data", values: rename_values("db-1", "volumes" => []))
      switch = switch!("on", on: edge, app: "db-1", state: "queued", at: Time.current)
      expect(locks.() { work(switch) }).to eq(%w[tf-config/tenants/ci tf-config/tenants/data])
      expect(locks.() { approved }).to eq(%w[tf-config/projects/network tf-config/tenants/ci tf-config/tenants/shop])
    end

    it "is about the instance by any of its names, its own tunnel, and those that route to it" do
      change = rename_change!(web)
      about = ->(*switch) { change.renames_with?(*switch) }
      expect([ about.("ci", "edge-9", "web-1"), about.("ci", "edge-9", "shop-1"), about.("shop", "web-1", "db-1"), about.("ci", "edge-1", "db-1") ]).to all(be(true))
      expect([ about.("ci", "edge-9", "db-1"), about.("ci", "web-1", "db-1") ]).to all(be(false))
      change.update_columns(rename_facts: change.rename_facts.merge("renamed_at" => Time.current.iso8601(6)))
      expect([ about.("ci", "edge-9", "shop-1"), about.("ci", "edge-9", "web-1") ]).to eq([ true, false ]) # another may have the old name since
    end

    it "is a switch that is queued or running on the instance, or on a tunnel that routes to it" do
      other = rename_instance!("db-1", values: rename_values("db-1", "volumes" => []))
      InstanceService.find_by!(name: "edge-1").update!(services: tunnel_services(route("app.example.net", "web-1"), route("db.example.net", "db-1")))
      main_file("tf-config/tenants/ci/instance_edge-1.services.yml", services_file("ci", "edge-1", tunnel_services(route("app.example.net", "web-1"), route("db.example.net", "db-1"))).content)
      switch = nil
      change = approved { switch = press("on", other.name).sole }
      expect(change).to have_attributes(state: "applying", merge_sha: nil, apply_wait: "switch")
      expect(change.apply_run.ci_wait["said"]).to eq("Waiting for db-1's maintenance to be turned on first.")
      expect(ChangePage.new(change).progress).to eq("Waiting for db-1's maintenance to be turned on first.")
      switch.update_columns(state: "running", started_at: Time.current, heartbeat_at: 1.hour.from_now)
      perform(Runs::ApplyJob, change.apply_run_id, change)
      expect(change).to have_attributes(state: "applying", merge_sha: nil)
      switch.update_columns(state: "succeeded", finished_at: Time.current, maintenance: { "outcome" => "switched" })
      # Nor is it kept waiting by one on another tunnel, of another instance.
      switch!("on", on: rename_instance!("edge-9", tenant: "ci", values: rename_values("edge-9", "volumes" => [])), app: "cache-1", state: "running")
      expect(perform(Runs::ApplyJob, change.apply_run_id, change)).to have_attributes(state: "applied", failure: nil)
    end

    it "is a rename that had its turn: the switch waits, says so, and goes on under the new name" do
      page_up!
      press("off", "web-1")
      run = switches.last
      seen = nil
      # From within the rename's first step, before its records have the new name.
      allow_any_instance_of(Runs::ApplyJob).to receive(:apply_root).and_wrap_original do |original, key, log|
        seen ||= begin
          work(run)
          [ run.parked?, status.state, status.waits_for, given("maintenance.yml") ]
        end
        original.call(key, log)
      end
      run.update_columns(state: "cancelled") # not there yet when the rename takes its turn
      change = proposed
      approved(change) { run.update_columns(state: "queued") && allow(Maintenance).to(receive(:switches_of).and_return([])) }
      expect(change.reload).to have_attributes(state: "applied", failure: nil)
      expect(seen).to eq([ true, :turning_off, %w[web-1 rename], [] ])
      expect(run.log_lines.pluck(:text).grep(/rename/)).to eq([ "Waiting for web-1's rename to end first." ])
      expect(Run.where(job_type: "tunnel_read").where("parameters->>'instance' = 'edge-1'").count).to eq(0) # nothing to look at yet
      travel 20.seconds
      expect(work(run)).to have_attributes(state: "succeeded", summary: "shop-1 is out of maintenance on edge-1's tunnel.")
      expect(given("maintenance.yml").sole).to include("maintenance_app" => "shop-1", "maintenance_renamed" => [ rename ])
      expect(status("shop-1").state).to eq(:off)
    end

    it "goes on at the tunnel's instance under its new name, when that was what was renamed" do
      page_up!
      run = press("off", "web-1").sole
      travel 1.minute
      # Its row alone, as edge-1's own files aren't among the stand-ins.
      change = rename_change!(rename_instance!("spare-1", tenant: "ci", values: rename_values("spare-1", "volumes" => [])), name: "edge-2", state: "applied", merge_sha:, merged_at: Time.current)
      change.update_columns(renamed_from: "edge-1", rename_step: "done", rename_facts: change.rename_facts.merge("renamed_at" => Time.current.iso8601(6)))
      [ edge, InstanceService.find_by!(name: "edge-1"), TunnelRead.find_by!(name: "edge-1") ].each { _1.update!(name: "edge-2") }
      host = { "edge-2-vm.example.net" => { "instance_tenant" => "ci", "instance_name" => "edge-2", "cloudflare_tunnel_tunnel_name" => "edge" } }
      fake.join("inventory_old.json").write({ "_meta" => { "hostvars" => host } }.to_json)
      ansible_answers("maintenance", "edge-2-vm.example.net", message: %(OP_WORKS_MAINTENANCE {"outcome": "switched"}))
      expect(Runs::MaintenanceJob.new(run.id).concurrency_key).to end_with("ansible:edge-2")
      expect(work(run)).to have_attributes(state: "succeeded", summary: "web-1 is out of maintenance on edge-2's tunnel.")
      expect(status.state).to eq(:off)
      expect(Run.where(job_type: "tunnel_read").last.parameters).to eq("tenant" => "ci", "instance" => "edge-2")
    end

    it "ends a switch that waited 15 minutes for a rename, with nothing switched" do
      page_up!
      run = press("off", "web-1").sole
      allow(Maintenance).to receive(:rename_in_way).and_return(ChangeRequest.new(kind: "rename", renamed_from: "web-1"))
      work(run)
      expect(run).to be_parked
      travel MaintenanceSwitch::STANDS_FOR + 1.second
      expect(work(run)).to have_attributes(state: "failed", failure_reason: "not_switched", summary: start_with("Maintenance didn't turn off: it waited too long."))
      expect(Maintenance.names).to eq([ "web-1" ])
    end
  end
end
