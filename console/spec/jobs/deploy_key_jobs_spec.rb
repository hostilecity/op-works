require "rails_helper"

# An instance's own deploy key on its way (DEPLOY-KEY-INSTANCE): into git with the change that makes the instance or that only adds the key, onto the
# approval, and onto the instance's record. And a change that waited with its tenant's key from before.
RSpec.describe "A deploy key's change" do
  include_context "terraform stand-ins"

  let(:laptop) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "a" * 32 ].pack("Na*Na*") ].pack('m0')} laptop" }
  let(:write) { { "write" => { "name" => "web-1", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } }
  let(:key) { { "public_key" => public_key(:second), "by" => operator.email, "at" => "2026-12-28T15:28:00Z" } }
  let(:own) { InstanceKey.file(tenant: "fleet", name: "web-1", key:) }
  let(:main) { fake.join("files/tf-config/tenants/fleet") }
  let(:lists) { [ laptop, "#{public_key} homelab-console-worker" ] }

  before do
    new_tenant!("fleet", interface_identifier: "opt9", root_written: true)
    travel_to Time.utc(2026, 12, 28, 15, 30)
    main.mkpath
    main.join("variables.tf").write("variable \"admin_ssh_public_keys\" {\n  type = list(string)\n}\n")
    fake.join("files/tf-config/generated").mkpath
    fake.join("files/tf-config/generated/ssh_keys.tfvars").write(Generated::PersonalKeysFile.new(lines: [ laptop ]).content)
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
    plans([ *lists, "#{public_key(:second)} web-1-deploy-key" ])
  end

  # Asked for after main's list was in one file.
  def add!(**) = SshKey.transaction { SshKey.addable! && SshKey.add!(**) }

  def plans(keys, action = "create")
    json = fleet_plan_with("web-1", action)
    vm = json["resource_changes"].find { _1["address"] == "module.web-1.vsphere_virtual_machine.this" }.merge!("mode" => "managed", "type" => "vsphere_virtual_machine")
    boot = "#cloud-config\n#{{ 'users' => [ { 'name' => 'engineer', 'ssh_authorized_keys' => keys } ] }.to_yaml}"
    vm["change"]["after"] = vm["change"]["after"].to_h.merge("extra_config" => { "guestinfo.userdata" => [ boot ].pack("m0") })
    plan_json(json)
  end

  def nothing_planned = plan_json(JSON.parse(file_fixture("plan_fleet.json").read).merge("resource_changes" => [], "output_changes" => {}))

  def request!(*files) = ChangeRequest.propose!(root: "fleet", title: "Request web-1", files: [ write, *files ], actor: operator)

  def proposed(change)
    Runs::ProposeJob.perform_now(change.latest_run.id)
    change.reload
  end

  def applied(change)
    stub_ci(ci_passed, branch: change.branch)
    answer("head", "c" * 40)
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    expect(change.reload.state).to eq("applied"), lines(change.apply_run).last
    change
  end

  def rows(change) = change.plan_summary["rows"].select { [ "SSH keys", "New deploy key", "Goes on", "Console's SSH key" ].include?(_1["label"]) }

  def web! = Instance.create!(tenant: "fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on")

  it "is written beside the instance's file, given to Terraform by that file alone, and shown with whose it is" do
    change = proposed(request!(own))
    expect(change.state).to eq("waiting_for_approval"), lines(change.latest_run).last
    expect(tool_calls("git", "add").sole["args"]).to eq(%w[add -- tf-config/tenants/fleet/instance_web-1.tf tf-config/tenants/fleet/instance_web-1.deploy.pub])
    expect(tool_calls("terraform", "plan").sole["args"]).to include("-var=admin_ssh_public_keys=#{lists.to_json}")
    expect(change.ssh_keys.map { _1.values_at("name", "kind") }).to eq([ %w[laptop personal], %w[Console console], [ "its deploy key", "deploy" ] ])
    expect(rows(change)).to eq([ { "label" => "SSH keys", "value" => "laptop, Console, and its deploy key" },
                                 { "label" => "New deploy key", "value" => "Opens web-1", "note" => "Made by #{operator.email}, 28 Dec 15:28 UTC", "lines" => [ console_key(:second) ] } ])
    plan_json(fleet_plan_with("web-1", "create"))
    change.update_columns(state: "rejected")
    unread = proposed(request!(InstanceKey.file(tenant: "fleet", name: "web-1", key: key.merge("pasted" => true))))
    expect(rows(unread)).to eq([ { "label" => "Console's SSH key", "value" => console_key }, { "label" => "New deploy key", "value" => "Opens web-1", "note" => "Pasted by #{operator.email}, 28 Dec 15:28 UTC", "lines" => [ "It couldn't be read from the plan", console_key(:second) ] } ])
  end

  # A first boot gives an instance every key that main lists.
  describe "while main lists a key that nobody added here" do
    let(:other) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "n" * 32 ].pack("Na*Na*") ].pack('m0')}" }
    let!(:known) { SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop)) }

    def listed!(*lines) = fake.join("files/tf-config/generated/ssh_keys.tfvars").write(Generated::PersonalKeysFile.new(lines:).content)

    it "makes no instance, and does again once the key is kept" do
      listed!(laptop, "#{other} who")
      expect(proposed(request!)).to have_attributes(state: "failed", plan_again?: true, failure: "the plan would make module.web-1.vsphere_virtual_machine.this, and main lists a key that nobody added in this console (who): look at it in Settings, SSH keys. Nothing was changed")
      row = SshKey.create!(kind: "personal", name: "who", public_key: other, fingerprint: Integrations::InstanceAccess.fingerprint(other), stranger: true)
      row.known!(actor: operator)
      expect(proposed(request!).failure).to be_nil
    end

    it "can't be approved, nor merged when it was before the key came" do
      change = proposed(request!)
      expect(change.state).to eq("waiting_for_approval")
      row = SshKey.create!(kind: "personal", name: "who", public_key: other, fingerprint: Integrations::InstanceAccess.fingerprint(other), stranger: true)
      said = "Main lists the SSH key who, which nobody added here, and a new instance would get it. Look at it in Settings, SSH keys."
      expect([ change.stranger_refusal, ChangePage.new(change).blocked, change.approve!(actor: operator, plan_hash: change.plan_hash) ]).to eq([ said, said, false ])
      row.update!(stranger: false)
      stub_ci(ci_passed, branch: change.branch)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      row.update!(stranger: true)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: "#{said} Nothing was merged")
    end

    it "lets the change that adds a key be planned while another's instance isn't made yet" do
      listed!(laptop)
      SshKey.taken!([])
      Tenants::Roots.vm.each { fake.join("files", Tenants::Roots.path(_1)).mkpath }
      expect(proposed(add!(name: "laptop-2", public_key: other, actor: operator))).to have_attributes(state: "waiting_for_approval", failure: nil)
    end
  end

  it "tells two keys of one name apart, so none passes for the owner's" do
    plans([ *lists, "#{public_key(:third)} laptop" ])
    expect(rows(proposed(request!)).first["value"]).to match(%r{\Alaptop \(SHA256:\S{8}…\), laptop \(SHA256:\S{8}…\), and Console\z})
  end

  # First boot runs what is in its data, and the approval would name only the keys.
  it "makes no instance, whatever the change is for, while a file of one that is made isn't one plain public key" do
    other = request!
    [ "#{public_key} a\nbootcmd: [ reboot ]\n", %(command="x" #{public_key} a\n), VmAccessSupport.pair(:first).first ].each do |text|
      main.join("instance_web-1.deploy.pub").write(text)
      expect(proposed(other).failure).to include("instance_web-1.deploy.pub isn't one public key").and include("Nothing was changed")
      expect(other.failure).not_to include("bootcmd", "PRIVATE")
      other.update_columns(state: "rejected")
      other = request!
    end
    main.join("instance_web-1.deploy.pub").delete
    main.join("instance_web-1.deploy.pub").make_symlink(main.join("variables.tf"))
    expect(proposed(other).failure).to include("isn't one public key")
  end

  it "makes no instance with a key on main that nobody approved, whatever the change is for" do
    file = main.join("instance_web-1.deploy.pub").tap { _1.write("#{public_key(:third)} x\n") }
    refused = "web-1 would get a deploy key that nobody approved in this console. Take instance_web-1.deploy.pub out in a pull request. Nothing was changed"
    change = proposed(request!)
    expect(change.failure).to include(refused)
    change.update_columns(state: "rejected")
    web = web! # as another change's plan sees it: made again
    resize = { "write" => write["write"].except("image_ovf").merge("name" => "app-1") }
    main.join("instance_app-1.tf").write(Generated::InstanceFile.new(tenant: "fleet", **resize["write"].merge("num_cpus" => 2).symbolize_keys).content)
    other = -> { proposed(ChangeRequest.propose!(root: "fleet", kind: "resize", title: "x", files: [ resize ], actor: operator)).tap { _1.update_columns(state: "rejected") }.failure.to_s }
    allow_any_instance_of(Runs::ProposeJob).to receive(:refuse_unexpected_plan!)
    expect(other.call).to include(refused)
    web.update!(deploy_key: { "public_key" => public_key(:third), "fingerprint" => console_key(:third), "stranger" => true })
    expect(other.call).to include(refused)
    web.update!(deploy_key: web.deploy_key.except("stranger"))
    expect(other.call).not_to include("deploy key")
    web.update!(deploy_key: nil)
    merged = request!(InstanceKey.file(tenant: "fleet", name: "web-1", key: key.merge("public_key" => public_key(:third))))
    merged.update_columns(state: "failed", merge_sha: "d" * 40, merged_at: Time.current) # and its apply failed
    expect(InstanceKey.approved?(public_key(:third), tenant: "fleet", name: "web-1")).to be(true)
    file.write("#{public_key} x\n")
    expect(InstanceKey.approved?(public_key, tenant: "fleet", name: "web-1")).to be(false)
    gone = ChangeRequest.create!(root: "fleet", kind: "retire", title: "x", state: "applied", files: [ { "delete" => "tf-config/tenants/fleet/instance_web-1.tf" } ], merge_sha: "e" * 40, merged_at: 1.minute.from_now, **ChangeRequest.requested_by(operator))
    expect([ gone, InstanceKey.approved?(public_key(:third), tenant: "fleet", name: "web-1") ]).to eq([ gone, false ])
  end

  it "is on the instance's record once it is made, whether the row is there by then or comes with the next plan" do
    change = proposed(request!(own))
    applied(change)
    record = { "public_key" => public_key(:second), "fingerprint" => console_key(:second), "by" => operator.email, "at" => "2026-12-28T15:28:00Z", "main_at" => be_present }
    found = Runs::TerraformPlan.new(fleet_plan_with("web-1", "create"))
    Runs::InstanceSync.new(run: change.apply_run, tenant: "fleet", plan: found, now: Time.current).call
    web = Instance.find_by!(name: "web-1")
    expect(web.deploy_key).to match(record)
    web.update!(deploy_key: nil)
    InstanceKey.saved!(change)
    expect(web.reload.deploy_key).to match(record)
    expect(Run.where(job_type: "ssh_keys")).to be_empty # its first boot gave it the key
    Runs::InstanceSync.new(run: change.apply_run, tenant: "fleet", plan: Runs::TerraformPlan.new(fleet_plan_with("other", "create")), now: Time.current).call
    expect(web.reload).to have_attributes(removed_at: be_present, deploy_key: nil)
  end

  it "goes on an instance that is there in a change of its own, once that is applied", :records_steps do
    web!.update!(power_state: "off")
    SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
    nothing_planned
    change = proposed(InstanceKey.propose!(instance: Instance.find_by!(name: "web-1"), key:, actor: operator))
    expect(change.state).to eq("waiting_for_approval"), lines(change.latest_run).last
    expect(tool_calls("git", "add").sole["args"]).to eq(%w[add -- tf-config/tenants/fleet/instance_web-1.deploy.pub])
    expect(change.plan_summary["rows"]).to eq([ { "label" => "New deploy key", "value" => "Opens web-1", "note" => "Made by #{operator.email}, 28 Dec 15:28 UTC", "lines" => [ console_key(:second) ] } ])
    expect(change.plan_summary["effects"].pluck("text")).to eq([ "web-1 is off: the key goes on once it's back", "laptop goes on too, where it's missing", "Whoever has it can do anything on web-1" ])
    expect(change.plan_summary).to include("complete" => true, "nothing" => false, "puts_key_on" => %w[web-1])
    applied(change)
    expect(Instance.find_by!(name: "web-1").deploy_key).to include("fingerprint" => console_key(:second), "main_at" => be_present)
    expect(Run.find_by!(job_type: "ssh_keys").parameters).to eq("tenant" => "fleet", "change_request" => change.id)
    expect(ChangeSteps.new(change).to_a.map { [ _1.label, _1.state ] }).to eq([ [ "Final checks", :done ], [ "Save the key", :done ], [ "Add the deploy key", :queued ] ])
  end

  it "stands though its run can't be started, and never takes the place of a key on main" do
    web!
    nothing_planned
    change = proposed(InstanceKey.propose!(instance: Instance.find_by!(name: "web-1"), key:, actor: operator))
    allow(Runs).to receive(:put_keys!).and_raise(ActiveRecord::ConnectionTimeoutError)
    applied(change)
    expect(lines(change.apply_run)).to include("Couldn't start changing the deploy key on web-1 (ConnectionTimeoutError): Try again in the instance's Settings starts it.")
    Instance.update_all(deploy_key: nil)
    main.join("instance_web-1.deploy.pub").write("#{public_key} by-hand\n")
    expect(proposed(InstanceKey.propose!(instance: Instance.find_by!(name: "web-1"), key:, actor: operator)).failure).to include("has another key than the one that was approved")
    ChangeRequest.last.update_columns(state: "rejected")
    main.join("instance_web-1.deploy.pub").write("#{public_key(:second)} web-1-deploy-key\n")
    expect(proposed(InstanceKey.propose!(instance: Instance.find_by!(name: "web-1"), key:, actor: operator)).failure).to include("instance_web-1.deploy.pub is on main already: nothing to add")
  end

  describe "replacing it" do
    let(:web) { web!.tap { _1.update!(deploy_key: { **key, "fingerprint" => console_key(:second), "main_at" => "2026-12-28T15:29:00Z" }, ssh_keys: [ { "fingerprint" => console_key(:second) } ]) } }
    let(:list) { main.join("instance_web-1.deploy.old") }

    before { main.join("instance_web-1.deploy.pub").write("#{public_key(:second)} web-1-deploy-key\n") }

    def replace!(pair = :third) = InstanceKey.propose!(instance: web.reload, key: key.merge("public_key" => public_key(pair)), actor: operator, replaces: web.deploy_key["fingerprint"])

    def off(*fingerprints) = fingerprints.map { { "fingerprint" => _1, "on" => "2026-12-28" } }

    it "is one change with both keys on its approval, and one run once it is applied" do
      web.update!(power_state: "off")
      nothing_planned
      change = proposed(replace!)
      expect(change.state).to eq("waiting_for_approval"), lines(change.latest_run).last
      expect(tool_calls("git", "add").sole["args"]).to eq(%w[add -- tf-config/tenants/fleet/instance_web-1.deploy.pub tf-config/tenants/fleet/instance_web-1.deploy.old])
      expect(change.files.last).to eq("old_keys" => { "tenant" => "fleet", "name" => "web-1", "keys" => off(console_key(:second)) })
      expect(change.plan_summary["rows"]).to eq([ { "label" => "New key goes on", "value" => "Opens web-1", "note" => "Made by #{operator.email}, 28 Dec 15:28 UTC", "lines" => [ console_key(:third) ] },
                                                  { "label" => "Old key comes off", "value" => "Stops working at the same time", "lines" => [ console_key(:second) ] }, { "label" => "Restarts", "value" => "Nothing" } ])
      expect(change.plan_summary["effects"].pluck("text")).to eq([ "web-1 is off: the new key goes on once it's back" ])
      applied(change)
      expect(web.reload).to have_attributes(deploy_key: include("fingerprint" => console_key(:third)), old_deploy_keys: [ console_key(:second) ], old_key_works?: true)
      expect(Run.find_by!(job_type: "ssh_keys").parameters).to eq("tenant" => "fleet", "change_request" => change.id)
    end

    it "keeps every earlier one on the list, and takes one off it that is used again" do
      list.write(Generated::OldKeysFile.new(tenant: "fleet", name: "web-1", keys: off(console_key(:third), console_key)).content)
      nothing_planned
      change = proposed(replace!)
      expect(change.files.last["old_keys"]["keys"]).to eq(off(console_key, console_key(:second))), change.failure
      proposed(change) # planned again: the same
      expect(change.files.last["old_keys"]["keys"]).to eq(off(console_key, console_key(:second)))
    end

    it "takes off the approved key too, where somebody put another in its file by hand" do
      web
      main.join("instance_web-1.deploy.pub").write("#{public_key} x\n")
      log = instance_double(RunLog, console: nil)
      Runs::SshKeysSync.new(repo: fake.join("files"), tenant: "fleet", log:, now: Time.current).call
      expect(web.reload.deploy_key).to include("stranger" => true, "fingerprint" => console_key)
      nothing_planned
      change = proposed(replace!)
      expect(change.files.last["old_keys"]["keys"]).to eq(off(console_key(:second), console_key)), change.failure
      expect(change.plan_summary["rows"].find { _1["label"] == "Old key comes off" }["lines"]).to eq([ console_key(:second), console_key ])
      applied(change)
      expect(web.reload).to have_attributes(deploy_key: include("fingerprint" => console_key(:third)).and(satisfy { !_1.key?("instead_of") }), old_deploy_keys: [ console_key(:second), console_key ], old_key_works?: true)
    end

    it "gets a run of its own behind one that began before it was approved" do
      nothing_planned
      change = proposed(replace!)
      busy = Runs.put_keys!(tenant: "fleet", actor: operator)
      busy.update_columns(state: "running", started_at: Time.current, heartbeat_at: Time.current)
      applied(change)
      expect(Run.where(job_type: "ssh_keys", state: "queued").sole.parameters["change_request"]).to eq(change.id)
      expect(Runs.put_keys!(tenant: "fleet", actor: operator, behind: true)).to be_nil # one waits already
    end

    it "is refused where main has another key than the one it replaces, or its list was edited" do
      main.join("instance_web-1.deploy.pub").write("#{public_key} x\n")
      nothing_planned
      expect(proposed(replace!).failure).to include("has another key than the one that was approved")
      ChangeRequest.last.update_columns(state: "rejected")
      list.write("x\n")
      expect(proposed(replace!).failure).to include("instance_web-1.deploy.old isn't as the console wrote it").and include("Nothing was pushed")
    end
  end

  describe "removing it" do
    let!(:web) { web!.tap { _1.update!(deploy_key: { **key, "fingerprint" => console_key(:second), "main_at" => "2026-12-28T15:29:00Z" }, ssh_keys: [ { "fingerprint" => console_key(:second) } ]) } }
    let(:file) { main.join("instance_web-1.deploy.pub") }

    before do
      file.write("#{public_key(:second)} web-1-deploy-key\n")
      plan_json(empty)
    end

    def empty(**more) = JSON.parse(file_fixture("plan_fleet.json").read).merge("resource_changes" => [], "output_changes" => {}, **more.transform_keys(&:to_s))

    def remove!(by: operator) = InstanceKey.remove!(instance: web.reload, actor: by, seen: web.deploy_key["fingerprint"])

    def again!
      ChangeRequest.where(kind: "deploy_key").find_each { _1.update_columns(state: "rejected") }
      web.reload.update!(deploy_key: web.deploy_key.except("removing"))
    end

    it "is one change that the code approved, off main first and then off the instance", :records_steps do
      main.join("instance_web-1.deploy.old").write(Generated::OldKeysFile.new(tenant: "fleet", name: "web-1", keys: [ { "fingerprint" => console_key(:third), "on" => "2026-12-01" } ]).content)
      change = remove!
      expect([ ChangeTitle.new(change).now, change.instance_name, change.paths, web.reload.deploy_key_change ]).to eq([ "Remove web-1's deploy key", "web-1", %w[tf-config/tenants/fleet/instance_web-1.deploy.pub], change ])
      expect(AuditEvent.where(action: Audit::Actions::INSTANCE_KEY_REMOVED).sole.changeset).to eq("fingerprint" => console_key(:second))
      expect(proposed(change)).to have_attributes(state: "applying", approved_by_label: operator.email), change.failure
      expect(lines(change.plan_run)).to include("It only takes the key out of git: the code that was given for it approves it.")
      expect(change.files).to eq([ { "delete" => "tf-config/tenants/fleet/instance_web-1.deploy.pub" }, { "old_keys" => { "tenant" => "fleet", "name" => "web-1", "keys" => [ { "fingerprint" => console_key(:third), "on" => "2026-12-01" }, { "fingerprint" => console_key(:second), "on" => "2026-12-28" } ] } } ])
      expect(change.recorded_paths).to eq(change.paths)
      expect(change.plan_summary["rows"]).to eq([ { "label" => "Deploy key", "value" => "Comes off web-1", "note" => "Deploys with it stop working", "lines" => [ console_key(:second) ] } ])
      stub_ci(ci_passed, branch: change.branch)
      answer("head", "c" * 40)
      Runs::ApplyJob.perform_now(change.apply_run_id)
      expect(change.reload.state).to eq("applied"), lines(change.apply_run).last
      expect(web.reload).to have_attributes(deploy_key: nil, old_deploy_keys: [ console_key(:third), console_key(:second) ], deploy_key_owed?: true)
      expect(Run.find_by!(job_type: "ssh_keys").parameters).to eq("tenant" => "fleet", "change_request" => change.id)
      expect(ChangeSteps.new(change).to_a.map { [ _1.label, _1.state ] }).to eq([ [ "Final checks", :done ], [ "Take the key off the list", :done ], [ "Take the deploy key off", :queued ] ])
    end

    it "takes off the approved key too, where somebody put another in its file by hand" do
      file.write("#{public_key} x\n")
      Runs::SshKeysSync.new(repo: fake.join("files"), tenant: "fleet", log: instance_double(RunLog, console: nil), now: Time.current).call
      expect(web.reload.deploy_key).to include("stranger" => true, "fingerprint" => console_key)
      change = proposed(remove!)
      expect(change.state).to eq("applying"), change.failure
      expect(change.old_keys).to eq([ console_key(:second), console_key ])
      expect(change.plan_summary["rows"].sole["lines"]).to eq([ console_key(:second), console_key ])
      InstanceKey.saved!(change)
      expect(web.reload).to have_attributes(deploy_key: nil, old_key_works?: true) # the approved one is still there
    end

    it "waits for an approval when its plan does anything at all" do
      marker = { "address" => "module.web-1.terraform_data.rebuild", "module_address" => "module.web-1", "mode" => "managed", "type" => "terraform_data", "name" => "rebuild", "change" => { "actions" => %w[create] } }
      moved = { "address" => "module.b.x.y", "previous_address" => "module.a.x.y", "mode" => "managed", "type" => "x", "name" => "y", "change" => { "actions" => %w[no-op] } }
      { "an update" => fleet_plan_with("web-1", "update"), "a rebuild marker" => empty(resource_changes: [ marker ]), "a record that moves" => empty(resource_changes: [ moved ]),
        "a failed check" => empty(checks: [ { "address" => { "to_display" => "check.x" }, "status" => "fail" } ]), "an output" => empty(output_changes: { "x" => { "actions" => %w[update] } }) }.each do |what, plan|
        plan_json(plan)
        expect(proposed(remove!).state).to eq("waiting_for_approval"), what
        again!
      end
      plan_json(empty(checks: [ { "address" => { "to_display" => "check.x" }, "status" => "pass" } ]))
      expect(proposed(remove!).state).to eq("applying")
    end

    it "is approved only by the code that was given for this key, this change and by this person, within a day" do
      removing = ->(**more) { web.reload.update!(deploy_key: web.deploy_key.merge("removing" => web.deploy_key["removing"].merge(more.stringify_keys))) }
      { "nobody's" => -> { web.reload.update!(deploy_key: web.deploy_key.except("removing")) }, "another person's" => -> { removing.(by: create(:operator, email: "joe@example.com").id) },
        "another change's" => -> { removing.(change: 1) }, "an old one's" => -> { removing.(at: 25.hours.ago.iso8601) } }.each do |whose, after|
        change = remove!
        after.()
        expect(proposed(change).state).to eq("waiting_for_approval"), whose
        again!
      end
      change = remove!
      proposed(change)
      change.update_columns(state: "waiting_for_approval")
      web.reload.update!(deploy_key: web.deploy_key.merge("fingerprint" => console_key))
      expect(InstanceKey.removal_allows(change)).to be_nil # another key's
    end

    it "keeps the key when it is rejected or fails before its merge, and its code counts for nothing then" do
      plan_json(fleet_plan_with("web-1", "update"))
      change = proposed(remove!)
      expect(change.reject!(actor: operator)).to be(true)
      expect(web.reload.deploy_key).to include("fingerprint" => console_key(:second)).and(satisfy { !_1.key?("removing") })
      file.write("#{public_key} x\n")
      failed = proposed(remove!)
      expect(failed.failure).to include("main has another deploy key for web-1 than the one that was removed: nothing was pushed")
      expect(web.reload.deploy_key).not_to have_key("removing")
      file.write("#{public_key(:second)} x\n")
      main.join("instance_web-1.deploy.old").write("x\n")
      expect(proposed(remove!).failure).to include("instance_web-1.deploy.old isn't as the console wrote it")
      change = remove!
      web.update!(deploy_key: nil)
      expect(proposed(change).failure).to include("web-1 has no deploy key any more: nothing was pushed")
    end

    it "waits for an approval where it was the tenant's and has no file of its own, as no key leaves git" do
      file.delete
      web.update!(deploy_key: web.deploy_key.except("main_at"))
      change = proposed(remove!)
      expect(change).to have_attributes(state: "waiting_for_approval", paths: %w[tf-config/tenants/fleet/instance_web-1.deploy.old]), change.failure
      expect([ change.instance_name, web.reload.deploy_key_change, ChangeRequest.pending_for(web) ]).to eq([ "web-1", change, change ])
      applied(change)
      expect(web.reload).to have_attributes(deploy_key: nil, old_deploy_keys: [ console_key(:second) ])
    end

    it "isn't asked for twice, for a key the page didn't show, or for another instance's file" do
      expect { InstanceKey.remove!(instance: web, actor: operator, seen: console_key) }.to raise_error(SshKey::Refused, /another by now/)
      change = remove!
      expect { remove! }.to raise_error(SshKey::Refused, /Change ##{change.id} is open/)
      list = { "old_keys" => { "tenant" => "fleet", "name" => "web-2", "keys" => [] } }
      [ [ *change.files, list ], [ { "delete" => "tf-config/tenants/fleet/instance_web-1.tf" } ], [ { "delete" => "tf-config/tenants/other/instance_web-1.deploy.pub" } ] ].each do |files|
        change.files = files
        expect(change.tap(&:valid?).errors[:files]).to include("must delete one instance's deploy key, and list it with those that were taken off it")
      end
      change.reload.update_columns(state: "rejected")
      web.reload.update!(deploy_key: nil)
      expect { InstanceKey.remove!(instance: web, actor: operator, seen: nil) }.to raise_error(SshKey::Refused, "web-1 has no deploy key")
    end
  end

  describe "a rebuild" do
    let(:web) { web!.tap { _1.update!(deploy_key: { **key, "fingerprint" => console_key(:second) }) } }

    def rebuild!(*files)
      main.join("instance_web-1.tf").write(Generated::InstanceFile.new(tenant: "fleet", **write["write"].symbolize_keys).content)
      id = ChangeRequest.maximum(:id).to_i + 1_000
      ChangeRequest.propose!(id:, root: "fleet", kind: "rebuild", title: "Rebuild web-1", files: [ { "write" => write["write"].merge("rebuild" => id.to_s) }, *files ], actor: operator)
    end

    it "writes a key that was the tenant's to the instance's own file, and one that main has already as it is" do
      plans([ *lists, "#{public_key(:second)} web-1-deploy-key" ], "replace")
      change = rebuild!(*InstanceKey.files_for(web))
      proposed(change)
      expect(tool_calls("git", "add").sole["args"].last).to eq("tf-config/tenants/fleet/instance_web-1.deploy.pub"), change.failure
      main.join("instance_web-1.deploy.pub").write("#{public_key(:second)} web-1-deploy-key\n")
      change.update_columns(state: "rejected")
      expect(proposed(rebuild!(*InstanceKey.files_for(web))).failure.to_s).not_to include("deploy.pub")
    end

    it "is refused while main has a key that nobody made here" do
      web
      main.join("instance_web-1.deploy.pub").write("#{public_key} x\n")
      expect(proposed(rebuild!).failure).to include("main has a deploy key for web-1 that nobody made in this console: look at it in the instance's Settings. Nothing was pushed")
      ChangeRequest.last.update_columns(state: "rejected")
      main.join("instance_web-1.deploy.pub").write("x\n")
      expect(proposed(rebuild!).failure).to include("isn't one public key").and include("Nothing was pushed")
    end
  end

  # A request that waited for approval with its tenant's key when a key became one instance's.
  describe "one from before" do
    let(:old) { { "deploy_key" => { "tenant" => "fleet", "public_key" => public_key(:second) } } }
    let(:tenants_file) { fake.join("files/tf-config/generated/ssh_keys").tap(&:mkpath).join("fleet.tfvars") }
    let(:given) { [ *lists, "#{public_key(:second)} fleet-deploy-key" ] }

    before { SshKey.create!(kind: "deploy", tenant: "fleet", name: "fleet", public_key: public_key(:second), fingerprint: console_key(:second), made_by_label: operator.email, made_at: Time.utc(2026, 12, 28, 9)) }

    it "applies as it was approved: the instance gets that key, and keeps it as its own" do
      there = Instance.create!(tenant: "fleet", name: "old-1", address: "module.old-1", in_git: true, in_state: true, power_state: "on")
      plans(given)
      change = proposed(request!(old))
      expect(change.state).to eq("waiting_for_approval"), lines(change.latest_run).last
      expect(tool_calls("terraform", "plan").sole["args"]).to include("-var=admin_ssh_public_keys=#{given.to_json}")
      expect(rows(change)).to eq([ { "label" => "SSH keys", "value" => "laptop, Console, and fleet" }, { "label" => "New deploy key", "value" => "Opens web-1", "note" => "Made by #{operator.email}, 28 Dec 09:00 UTC", "lines" => [ console_key(:second) ] } ])
      # As the release before left it: approved for old-1 too.
      change.update_columns(plan_summary: change.plan_summary.merge("puts_key_on" => %w[old-1], "puts_key" => console_key(:second)))
      tenants_file.write(Generated::DeployKeyFile.new(tenant: "fleet", public_key: public_key(:second)).content)
      applied(change)
      web!.update!(ssh_keys: change.ssh_keys)
      expect(tool_calls("terraform", "plan").last["args"]).to include("-var=admin_ssh_public_keys=#{given.to_json}")
      expect(there.reload.deploy_key).to include("fingerprint" => console_key(:second))
      expect(Run.where(job_type: "ssh_keys").sole.root).to eq("fleet")
      InstanceKey.carry_over!("fleet")
      expect(Instance.find_by!(name: "web-1").deploy_key).to include("fingerprint" => console_key(:second), "by" => operator.email)
    end

    it "still gives it where main had that key already, says so when its key is another by now, and reads the tenant's file for no other change" do
      tenants_file.write(Generated::DeployKeyFile.new(tenant: "fleet", public_key: public_key(:second)).content)
      plans(given)
      change = request!
      change.update_columns(ssh_keys: [ { "name" => "fleet", "fingerprint" => console_key(:second), "kind" => "deploy" } ])
      expect(rows(proposed(change)).first["value"]).to eq("laptop, Console, and fleet")
      expect(Object.new.extend(Runs::MainMoved).send(:key_files, change)).to eq([ "tf-config/generated/ssh_keys/fleet.tfvars" ])
      SshKey.update_all(fingerprint: console_key(:third))
      log = instance_double(RunLog, console: nil)
      change.update_columns(state: "applied", plan_summary: change.plan_summary.merge("puts_key_on" => %w[old-1], "puts_key" => console_key(:second)))
      Runs::ApplyJob.new.tap { _1.instance_variable_set(:@run, change.latest_run) }.send(:put_deploy_key, change, log)
      expect(log).to have_received(:console).with("fleet's deploy key is another by now, so it goes on no other instance.")
      change.update_columns(state: "rejected")
      fresh = proposed(request!(own))
      expect(tool_calls("terraform", "plan").last["args"]).to include("-var=admin_ssh_public_keys=#{lists.to_json}")
      expect(Object.new.extend(Runs::MainMoved).send(:key_files, fresh)).to eq([])
      tenants_file.write("x\n")
      fresh.update_columns(state: "rejected")
      expect(proposed(request!(old)).failure).to include("fleet.tfvars")
      ChangeRequest.last.update_columns(state: "rejected")
      approved = request!.tap { _1.update_columns(ssh_keys: [ { "name" => "fleet", "fingerprint" => console_key(:second), "kind" => "deploy" } ]) }
      expect(proposed(approved).failure).to include("fleet.tfvars").and include("Nothing was planned")
    end

    it "for the instances that were there says what was approved, and each keeps the key as its own" do
      web!
      nothing_planned
      change = proposed(ChangeRequest.propose!(root: "fleet", kind: "deploy_key", title: "Add fleet's deploy key", files: [ old ], actor: operator))
      expect([ change.instance_name, ChangeTitle.new(change).now ]).to eq([ "", "Add fleet's deploy key" ])
      expect(change.plan_summary["rows"].map { _1["label"] }).to eq([ "New deploy key", "Goes on" ])
      applied(change)
      expect(Instance.find_by!(name: "web-1").deploy_key).to include("fingerprint" => console_key(:second))
    end
  end

  describe "a key for every instance" do
    let(:added) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "n" * 32 ].pack("Na*Na*") ].pack('m0')}" }
    let(:list) { fake.join("files/tf-config/generated/ssh_keys.tfvars") }

    before do
      Instance.create!(tenant: "fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on")
      Instance.create!(tenant: "fleet", name: "off-1", address: "module.off-1", in_git: true, in_state: true, power_state: "off")
      SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
      Tenants::Roots.vm.each { fake.join("files", Tenants::Roots.path(_1)).mkpath }
      list.write(Generated::PersonalKeysFile.new(lines: [ laptop, "#{public_key} homelab-console-worker" ]).content)
      plan_json(JSON.parse(file_fixture("plan_fleet.json").read).merge("resource_changes" => [], "output_changes" => {}))
    end

    it "joins main's own list, planned in every instance root, waits for an approval, then goes on the instances", :records_steps do
      change = proposed(add!(name: "laptop-2", public_key: "#{added} jane@home", actor: operator))
      expect(change.state).to eq("waiting_for_approval"), lines(change.latest_run).last
      expect(change.roots).to eq(Tenants::Roots.vm)
      expect(tool_calls("terraform", "plan").size).to eq(change.roots.size)
      expect(tool_calls("terraform", "plan").first["args"].join(" ")).to include("generated/ssh_keys.tfvars")
      expect(change.files.first["personal_keys"]["lines"]).to eq([ laptop, "#{public_key} homelab-console-worker", "#{added} laptop-2" ])
      expect(change.plan_summary["rows"]).to eq([ { "label" => "New SSH key", "value" => "laptop-2", "lines" => [ Integrations::InstanceAccess.fingerprint(added) ] },
                                                  { "label" => "Goes on", "value" => "All 2 instances", "note" => "off-1 and web-1. off-1 is off: it goes on once it's back" } ])
      expect(change.plan_summary).to include("nothing" => false, "effects" => [ { "level" => "note", "text" => "Whoever has it can do anything on every instance" } ])
      applied(change)
      expect(SshKey.personal.last).to have_attributes(name: "laptop-2", public_key: added, everywhere_at: be_present, stranger: false, made_by_label: operator.email)
      expect(Run.where(job_type: "ssh_keys").pluck(:root)).to eq(%w[fleet])
      expect(ChangeSteps.new(change).to_a.map { [ _1.label, _1.state ] }).to eq([ [ "Final checks", :done ], [ "Save the key", :done ] ])
    end

    it "takes another's place, whose fingerprint goes with those that were taken off, in one change" do
      gone = fake.join("files/tf-config/generated/ssh_keys_removed.yml")
      gone.write(Generated::RemovedKeysFile.new(keys: [ { "fingerprint" => Integrations::InstanceAccess.fingerprint(added), "name" => "old", "on" => "2026-12-27" } ]).content)
      old = SshKey.personal.sole
      Instance.update_all(ssh_keys: [ { "fingerprint" => old.fingerprint } ])
      change = proposed(add!(rotates: old, public_key: added, actor: operator))
      expect(change.state).to eq("waiting_for_approval"), change.failure
      expect(change.files.first["personal_keys"]["lines"]).to eq([ "#{added} laptop", "#{public_key} homelab-console-worker" ])
      expect(change.files.last["removed_keys"]["keys"]).to eq([ { "fingerprint" => old.fingerprint, "name" => "laptop", "on" => "2026-12-28" } ])
      expect(change.plan_summary["rows"].map { _1.values_at("label", "value", "note", "lines") }).to eq([ [ "New key", "laptop", nil, [ Integrations::InstanceAccess.fingerprint(added) ] ], [ "Goes on", "All 2 instances", "off-1 and web-1. off-1 is off: it goes on once it's back", nil ],
                                                                                                      [ "Old key", "Comes off as the new one goes on", nil, [ old.fingerprint ] ], [ "Restarts", "Nothing", nil, nil ] ])
      expect(SshKey.losing("fleet")).to eq([]) # nothing goes before he approves
      applied(change)
      expect([ SshKey.personal.pluck(:public_key), RemovedSshKey.pluck(:fingerprint), SshKey.owed("fleet").map(&:name), Run.where(job_type: "ssh_keys").count ]).to eq([ [ added ], [ old.fingerprint ], %w[off-1 web-1], 1 ])

      # A console whose database is older reads the same from main.
      list.write(Generated::PersonalKeysFile.new(lines: change.files.first["personal_keys"]["lines"]).content)
      gone.write(Generated::RemovedKeysFile.new(keys: change.files.last["removed_keys"]["keys"]).content)
      [ SshKey, RemovedSshKey ].each(&:delete_all)
      vm_access!
      Runs::SshKeysSync.new(repo: fake.join("files"), tenant: "fleet", log: instance_double(RunLog, console: nil), now: 1.minute.from_now).call
      expect([ SshKey.personal.pluck(:name, :stranger), RemovedSshKey.pluck(:name) ]).to eq([ [ [ "laptop", false ] ], %w[laptop] ])
    end

    it "takes no other's place than that of one of his that main has" do
      vm_access!
      change = add!(rotates: SshKey.personal.sole, public_key: added, actor: operator)
      list.write(Generated::PersonalKeysFile.new(lines: [ "#{public_key} homelab-console-worker" ]).content)
      expect(proposed(change).failure).to include("main hasn't got the key that it takes the place of: nothing was pushed")
      change.update_columns(state: "rejected")
      SshKey.personal.sole.update!(fingerprint: console_key)
      SshKey.taken!([ console_key ])
      expect(proposed(add!(rotates: SshKey.personal.sole, public_key: added, actor: operator)).failure).to include("that is the console's own key: nothing was pushed")
    end

    describe "rotating the console's own" do
      let(:rotation) { ConsoleKeyRotation.last }
      let(:gone) { fake.join("files/tf-config/generated/ssh_keys_removed.yml") }

      before do
        vm_access!
        OperatorAllowlistEntry.create!(email: operator.email)
        allow(ConsoleKeyRotation).to receive(:refusal)
        SshKey.addable!
        Instance.update_all(console_key: console_key)
      end

      # Every text the console keeps of its runs and changes.
      def kept = [ RunLogLine.pluck(:text), ChangeRequest.all.map { _1.attributes.to_json }, AuditEvent.all.map { _1.attributes.to_json }, Run.all.map { _1.attributes.to_json } ].flatten.join("\n")

      it "is made and sealed by the worker, goes on main beside the old one, and the same approval takes the old one off main" do
        Instance.create!(tenant: "fleet", name: "by-hand-1", address: "module.by-hand-1", in_git: true, in_state: true, power_state: "on")
        change = proposed(ConsoleKeyRotation.start!(actor: operator))
        expect(change).to have_attributes(state: "waiting_for_approval", title: "Rotate the console's SSH key"), change.failure
        secret = rotation.new_key
        expect(Integrations::Checks::VmAccess.public_key(secret)).to start_with(rotation.new_public_key)
        expect([ rotation.new_box.include?("PRIVATE"), secret.lines[1..-2].none? { kept.include?(_1.strip) }, rotation.inspect.include?("OWC1") ]).to eq([ false, true, false ])
        expect(change.files.first["personal_keys"]["lines"]).to eq([ laptop, "#{public_key} homelab-console-worker", "#{rotation.new_public_key} homelab-console-worker" ])
        expect(change.plan_summary["rows"].map { _1.values_at("label", "value", "lines") }).to eq([
          [ "New key", "Console, Ed25519", [ rotation.new_fingerprint ] ], [ "Goes on", "All 2 instances", nil ],
          [ "Old key", "Taken off once the console has signed in with the new one on all 2, in a second pull request that this approves too", [ console_key ] ],
          [ "Not on", "by-hand-1", nil ], [ "Restarts", "Nothing", nil ] ])
        expect(change.plan_summary["effects"].map { _1["text"] || _1.values.last }).to include("The console's database is backed up before the old key goes")

        applied(change)
        expect(rotation.reload).to have_attributes(state: "putting", approved_by_id: operator.id)
        expect(Run.where(job_type: "ssh_keys").pluck(:root)).to eq(%w[fleet])

        list.write(Generated::PersonalKeysFile.new(lines: [ laptop, "#{added} laptop-2", "#{public_key} homelab-console-worker", "#{rotation.new_public_key} homelab-console-worker" ]).content)
        rotation.update!(state: "clearing")
        Instance.update_all(ssh_keys: [ { "fingerprint" => rotation.new_fingerprint } ])
        Integration.for("vm_access").update!(check_results: [ { "ok" => true, "text" => "Its public key: #{rotation.new_public_key}" } ]) # as the switch left it
        rotation.go_on!
        off = proposed(rotation.removal_change)
        expect(off).to have_attributes(state: "applying", approved_by_label: operator.email, title: "Take the console's old key off main"), off.failure
        expect(off.files.first["personal_keys"]["lines"]).to eq([ laptop, "#{added} laptop-2", "#{rotation.new_public_key} homelab-console-worker" ])
        expect(off.files.last["removed_keys"]["keys"]).to eq([ { "fingerprint" => console_key, "name" => "Console's old key", "on" => "2026-12-28" } ])
        stub_ci(ci_passed, branch: off.branch)
        answer("head", "c" * 40)
        Runs::ApplyJob.perform_now(off.apply_run_id)
        expect(off.reload.state).to eq("applied"), lines(off.apply_run).last
        expect(rotation.reload).to have_attributes(state: "finished", old_box: nil, new_box: nil)
        expect(RemovedSshKey.sole.name).to eq("Console's old key")
      end

      it "goes on with the pair it made when its run is tried again, and deletes it when it is rejected" do
        change = ConsoleKeyRotation.start!(actor: operator)
        2.times { rotation.made! }
        made = rotation.reload.new_public_key
        expect(proposed(change).files.first.dig("personal_keys", "add", "public_key")).to eq(made)
        change.reject!(actor: operator)
        expect(rotation.reload).to have_attributes(state: "stopped", new_box: nil)
        expect { rotation.made! }.to raise_error(Runs::Failure, /the rotation has ended/)
        expect(proposed(ConsoleKeyRotation.start!(actor: operator)).files.first.dig("personal_keys", "add", "public_key")).not_to eq(made)
      end

      it "ends with a change that failed for good, and waits with one that can be planned again" do
        list.write("nothing of the console's\n")
        change = proposed(ConsoleKeyRotation.start!(actor: operator))
        expect([ change.state, rotation.state, rotation.new_box ]).to eq([ "failed", "stopped", nil ])
      end

      it "is refused when its change is another's by then" do
        change = ConsoleKeyRotation.start!(actor: operator)
        rotation.update!(change_request_id: 1)
        expect(proposed(change).failure).to include("the rotation has ended: nothing was pushed")
      end
    end

    describe "removing one" do
      let!(:spare) { SshKey.create!(kind: "personal", name: "laptop-2", public_key: added, fingerprint: Integrations::InstanceAccess.fingerprint(added)) }
      let(:row) { SshKey.personal.find_by!(name: "laptop") }
      let(:gone) { fake.join("files/tf-config/generated/ssh_keys_removed.yml") }
      let(:removed) { { "fingerprint" => row.fingerprint, "name" => "laptop", "on" => "2026-12-28" } }

      before { list.write(Generated::PersonalKeysFile.new(lines: [ laptop, "#{added} laptop-2", "#{public_key} homelab-console-worker" ]).content) }

      def remove!(by: operator) = row.reload.remove!(actor: by, seen: row.removal_as)

      def again!
        ChangeRequest.where(kind: "ssh_key").find_each { _1.update_columns(state: "rejected") }
        row.reload.update!(removing: nil)
      end

      def empty(**more) = JSON.parse(file_fixture("plan_fleet.json").read).merge("resource_changes" => [], "output_changes" => {}, **more.transform_keys(&:to_s))

      it "goes off main in one change that the code approved, planned in every instance root", :records_steps do
        gone.write(Generated::RemovedKeysFile.new(keys: [ removed.merge("fingerprint" => console_key(:third), "name" => "old") ]).content)
        entry = removed
        change = remove!
        expect(SshKey.without_earlier([ laptop, "#{added} laptop-2" ])).to eq([ "#{added} laptop-2" ]) # no instance is made with it from here on
        proposed(change)
        expect(change).to have_attributes(state: "applying", approved_by_label: operator.email), change.failure
        expect(tool_calls("terraform", "plan").size).to eq(Tenants::Roots.vm.size)
        expect(change.files.first["personal_keys"]["lines"]).to eq([ "#{added} laptop-2", "#{public_key} homelab-console-worker" ])
        expect(change.files.last["removed_keys"]["keys"].last).to eq(entry)
        expect(change.recorded_paths).to eq(change.paths)
        expect(row.reload.removing["started"]).to be(true)
        expect(change.plan_summary["rows"]).to eq([ { "label" => "SSH key", "value" => "laptop", "note" => "Comes off every instance", "lines" => [ entry["fingerprint"] ] } ])
        Instance.update_all(ssh_keys: [ { "fingerprint" => entry["fingerprint"] } ])
        stub_ci(ci_passed, branch: change.branch)
        answer("head", "c" * 40)
        Runs::ApplyJob.perform_now(change.apply_run_id)
        expect(change.reload.state).to eq("applied"), lines(change.apply_run).last
        expect(SshKey.personal.pluck(:name)).to eq(%w[laptop-2])
        expect(RemovedSshKey.sole).to have_attributes(name: "laptop", removed_on: Date.new(2026, 12, 28))
        expect(SshKey.losing("fleet").map(&:name)).to eq(%w[off-1 web-1])
        expect(ChangeSteps.new(change).to_a.map { [ _1.label, _1.state ] }).to eq([ [ "Final checks", :done ], [ "Take the key off the list", :done ] ])

        # Added again, it isn't one of those that go.
        list.write(Generated::PersonalKeysFile.new(lines: change.files.first["personal_keys"]["lines"]).content)
        gone.write(Generated::RemovedKeysFile.new(keys: change.files.last["removed_keys"]["keys"]).content)
        back = proposed(add!(name: "laptop", public_key: laptop, actor: operator))
        expect(back.files.last["removed_keys"]["keys"].pluck("name")).to eq(%w[old]), back.failure
        SshKey.added_by(back)
        expect(RemovedSshKey.count).to eq(0)
      end

      it "waits for an approval when the plan of any root does anything" do
        plan_json(fleet_plan_with("web-1", "update"))
        expect(proposed(remove!).state).to eq("waiting_for_approval")
        again!
        expect(Runs::CombinedPlan.new("a" => Runs::TerraformPlan.new(empty), "b" => Runs::TerraformPlan.new(fleet_plan_with("web-1", "update"))).does_nothing?).to be(false)
        plan_json(empty)
        expect(proposed(remove!).state).to eq("applying")
      end

      it "is approved only by the code that was given for this key, this change and by this person, within a day" do
        removing = ->(**more) { row.reload.update!(removing: row.removing.merge(more.stringify_keys)) }
        { "nobody's" => -> { row.reload.update!(removing: nil) }, "another person's" => -> { removing.(by: create(:operator, email: "joe@example.com").id) }, "another change's" => -> { removing.(change: 1) }, "an old one's" => -> { removing.(at: 25.hours.ago.iso8601) } }.each do |whose, after|
          change = remove!
          after.()
          expect(proposed(change).state).to eq("waiting_for_approval"), whose
          again!
        end
      end

      it "is refused where main hasn't got it, or would be left with the console's keys alone, and the key stays" do
        list.write(Generated::PersonalKeysFile.new(lines: [ "#{added} laptop-2", "#{public_key} homelab-console-worker" ]).content)
        expect(proposed(remove!).failure).to include("main hasn't got that key: nothing was pushed")
        expect(row.reload).to have_attributes(removing: nil, off_since: nil) # it was never on its way off
        expect(Run.where(job_type: "ssh_keys")).to be_empty
        vm_access!
        SshKey.console_seen!(console_key)
        list.write(Generated::PersonalKeysFile.new(lines: [ laptop, "#{public_key} homelab-console-worker" ]).content)
        expect(proposed(remove!).failure).to include("it is the last key on main but the console's own: nothing was pushed")
        row.reload.update_columns(fingerprint: console_key)
        allow(row).to receive(:earlier_console?).and_return(false)
        expect(proposed(remove!).failure).to include("that is the console's own key: nothing was pushed")
        allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "held")
        expect { remove! }.to raise_error(SshKey::Refused, "held")
      end
    end

    it "stands though its runs can't be started" do
      change = add!(name: "laptop-2", public_key: added, actor: operator)
      change.update_columns(state: "applied")
      allow(Runs).to receive(:put_owed_keys!).and_raise(ActiveRecord::ConnectionTimeoutError)
      log = instance_double(RunLog, console: nil)
      Runs::ApplyJob.new.send(:put_personal_key, change, log)
      expect(log).to have_received(:console).with("Couldn't start adding the key to the instances (ConnectionTimeoutError): the daily run does.")
      expect(SshKey.personal.last.everywhere_at).to be_present
    end

    it "is refused when main has it, or a list that isn't the console's" do
      list.write(Generated::PersonalKeysFile.new(lines: [ laptop, "#{added} other" ]).content)
      change = proposed(add!(name: "laptop-2", public_key: added, actor: operator))
      expect(change.failure).to include("main has that key already: nothing was pushed")
      list.write("admin_ssh_public_keys = []\n")
      change.update_columns(state: "rejected")
      expect(proposed(add!(name: "laptop-2", public_key: added, actor: operator)).failure).to include("isn't as the console wrote it, so nobody knows which keys belong on the instances").and include("Nothing was pushed")
    end

    it "waits until shared.tfvars has no list of its own, which the console can't write" do
      fake.join("files/tf-config/shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{public_key} homelab-console-worker\",\n]\n")
      change = proposed(add!(name: "laptop-2", public_key: added, actor: operator))
      expect(change.failure).to eq("tf-config/shared.tfvars still lists the keys too, for the console's last release: take the list out there first. Nothing was pushed")
      expect(change.pr_number).to be_nil
    end

    it "plans nothing with a list that isn't the console's" do
      list.write("admin_ssh_public_keys = []\n")
      change = proposed(ChangeRequest.propose!(root: "fleet", kind: "deploy_key", title: "Add web-1's deploy key", files: [ own ], actor: operator))
      expect(change.failure).to eq("tf-config/generated/ssh_keys.tfvars isn't as the console wrote it, so nobody knows which keys belong on the instances. Put it back as it was in a pull request. Nothing was planned")
      expect(tool_calls("terraform", "plan")).to be_empty
    end

    it "takes no other shape" do
      [ [ { "personal_keys" => { "add" => nil, "roots" => [ "fleet" ], "lines" => [ laptop ] } } ], [ { "personal_keys" => { "add" => {}, "roots" => [], "lines" => [ laptop ] } } ] ].each do |files|
        expect(ChangeRequest.new(root: "network", kind: "ssh_key", title: "x", files:, **ChangeRequest.requested_by(operator)).tap(&:valid?).errors[:files]).to include("must add one key to the list of those on every instance, or take one off it")
      end
    end
  end

  it "is deleted with its instance, as main has it, beside its services" do
    web!
    main.join("instance_web-1.tf").write(Generated::InstanceFile.new(tenant: "fleet", **write["write"].symbolize_keys).content)
    main.join("instance_web-1.deploy.pub").write("#{public_key(:second)} web-1-deploy-key\n")
    main.join("instance_web-1.deploy.old").write(Generated::OldKeysFile.new(tenant: "fleet", name: "web-1", keys: []).content)
    main.join("instance_web-1.services.yml").write(Generated::Header.wrap("docker: {}\n"))
    plan_json(fleet_plan_with("web-1", "delete"))
    change = proposed(ChangeRequest.propose!(root: "fleet", kind: "retire", title: "Retire web-1", files: [ { "delete" => "tf-config/tenants/fleet/instance_web-1.tf" } ], actor: operator))
    expect(change.paths).to eq(%w[instance_web-1.tf instance_web-1.deploy.pub instance_web-1.deploy.old instance_web-1.services.yml].map { "tf-config/tenants/fleet/#{_1}" }), change.failure
  end
end
