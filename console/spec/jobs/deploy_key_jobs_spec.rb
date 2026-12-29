require "rails_helper"

# A tenant's deploy key on its way to an instance (SSH-KEYS): into git with the change that makes the instance, into the plan,
# onto the approval, and onto the instance's record once it is made.
RSpec.describe "A deploy key's change" do
  include_context "terraform stand-ins"

  let(:laptop) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "a" * 32 ].pack("Na*Na*") ].pack('m0')} laptop" }
  let!(:tenant) { new_tenant!("fleet", interface_identifier: "opt9", root_written: true, deploy_key_not_needed: false) }
  let(:write) { { "write" => { "name" => "web-1", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } }
  let(:change) { ChangeRequest.propose!(root: "fleet", title: "Request web-1", files: [ write, *SshKey.files_for("fleet") ], actor: operator) }
  let(:given) { [ laptop, "#{public_key} homelab-console-worker", "#{public_key(:second)} fleet-deploy-key" ] }

  before do
    travel_to Time.utc(2026, 12, 28, 15, 30)
    root = fake.join("files/tf-config/tenants/fleet").tap(&:mkpath)
    root.join("variables.tf").write("variable \"admin_ssh_public_keys\" {\n  type = list(string)\n}\n")
    fake.join("files/tf-config/generated").mkpath
    fake.join("files/tf-config/shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n]\n")
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    plans(given)
  end

  def plans(keys)
    json = fleet_plan_with("web-1", "create")
    vm = json["resource_changes"].find { _1["address"] == "module.web-1.vsphere_virtual_machine.this" }
    boot = "#cloud-config\n#{{ 'users' => [ { 'name' => 'engineer', 'ssh_authorized_keys' => keys } ] }.to_yaml}"
    vm["change"]["after"] = vm["change"]["after"].to_h.merge("extra_config" => { "guestinfo.userdata" => [ boot ].pack("m0") })
    plan_json(json)
  end

  def proposed
    SshKey.make!(tenant:, public_key: public_key(:second), actor: operator) unless SshKey.deploy_of("fleet")
    Runs::ProposeJob.perform_now(change.latest_run.id)
    change.reload
  end

  def rows = change.plan_summary["rows"].select { [ "SSH keys", "Deploy key", "New deploy key", "Also goes on", "Goes on", "Console's SSH key" ].include?(_1["label"]) }

  it "is written beside the instance's file, given to Terraform, and shown new with who made it and where else it goes" do
    old = Instance.create!(tenant: "fleet", name: "old-1", address: "module.old-1", in_git: true, in_state: true)
    SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
    expect(proposed.state).to eq("waiting_for_approval"), lines(change.latest_run).last
    expect(tool_calls("git", "add").sole["args"]).to eq(%w[add -- tf-config/tenants/fleet/instance_web-1.tf tf-config/generated/ssh_keys/fleet.tfvars])
    expect(tool_calls("terraform", "plan").sole["args"]).to include("-var=admin_ssh_public_keys=#{given.to_json}")
    expect(change.ssh_keys.map { _1.values_at("name", "kind") }).to eq([ %w[laptop personal], %w[Console console], %w[fleet deploy] ])
    expect(rows).to eq([ { "label" => "SSH keys", "value" => "laptop, Console, and fleet" },
                         { "label" => "New deploy key", "value" => "fleet", "note" => "Made by #{operator.email}, 28 Dec 15:30 UTC, never used", "lines" => [ console_key(:second) ] },
                         { "label" => "Also goes on", "value" => "old-1", "note" => "laptop goes on too, where it's missing" } ])
    old.update!(ssh_keys: [ { "fingerprint" => Integrations::InstanceAccess.fingerprint(laptop) } ])
    summary = Runs::ChangeSummary.new(change, Runs::TerraformPlan.new(fleet_plan_with("web-1", "create"))).to_h
    expect(summary["rows"].find { _1["label"] == "Also goes on" }.to_h["note"]).to be_nil
    ChangeRequest.new(kind: "move", root: "fleet", source_root: "shop", title: "Move app-1", files: [ { "write" => { "name" => "app-1" } } ], target_path: "tf-config/tenants/fleet/instance_app-1.tf", state: "waiting_for_approval", **ChangeRequest.requested_by(operator)).save!(validate: false)
    summary = Runs::ChangeSummary.new(change, Runs::TerraformPlan.new(fleet_plan_with("web-1", "create"))).to_h
    expect(summary["rows"].find { _1["label"] == "Also goes on" }.to_h["note"]).to eq("app-1 gets it too, once moved here")
  end

  it "is just one of the keys once it was on an instance" do
    SshKey.make!(tenant:, public_key: public_key(:second), actor: operator).update!(used_at: Time.current)
    expect(proposed && rows.map { _1["label"] }).to eq([ "SSH keys" ])
  end

  it "says so of a key on main that nobody made in this console, and refuses a file that isn't the console's" do
    keys = fake.join("files/tf-config/generated/ssh_keys").tap(&:mkpath)
    keys.join("fleet.tfvars").write(Generated::DeployKeyFile.new(tenant: "fleet", public_key: public_key(:second)).content)
    Runs::ProposeJob.perform_now(change.latest_run.id)
    expect(change.reload && rows.second).to include("label" => "New deploy key", "note" => "Nobody made it in this console: check whose it is")
    change.update_columns(state: "rejected")
    keys.join("fleet.tfvars").write("deploy_ssh_public_keys = []\n")
    again = ChangeRequest.propose!(root: "fleet", title: "Request web-1", files: [ write ], actor: operator)
    Runs::ProposeJob.perform_now(again.latest_run.id)
    expect(again.reload.failure).to include("fleet.tfvars isn't as the console wrote it, so fleet's deploy key can't be read").and include("Nothing was planned")
  end

  it "still says whose the deploy key is when the plan doesn't say which keys the instance gets" do
    plan_json(fleet_plan_with("web-1", "create"))
    made = "Made by #{operator.email}, 28 Dec 15:30 UTC"
    console = { "label" => "Console's SSH key", "value" => console_key }
    unread = [ "It couldn't be read from the plan", console_key(:second) ]
    keys = fake.join("files/tf-config/generated/ssh_keys").tap(&:mkpath)
    keys.join("fleet.tfvars").write(Generated::DeployKeyFile.new(tenant: "fleet", public_key: public_key(:second)).content)
    expect(proposed && rows).to eq([ console, { "label" => "New deploy key", "value" => "fleet", "note" => "#{made}, never used", "lines" => unread } ])
    expect(change.ssh_keys).to be_nil
    SshKey.deploy_of("fleet").update!(used_at: Time.current)
    change.update_columns(state: "rejected")
    again = ChangeRequest.propose!(root: "fleet", title: "Request web-1", files: [ write ], actor: operator)
    Runs::ProposeJob.perform_now(again.latest_run.id)
    expect(again.reload.plan_summary["rows"]).to include(console, { "label" => "Deploy key", "value" => "fleet", "note" => made, "lines" => unread })
  end

  it "tells two keys of one name apart, so none passes for the owner's" do
    plans([ *given, "#{public_key(:third)} laptop" ])
    expect(proposed && rows.first["value"]).to match(%r{\Alaptop \(SHA256:\S{8}…\), laptop \(SHA256:\S{8}…\), Console, and fleet\z})
  end

  it "is on the instance's record, and used, once it is made" do
    proposed
    Instance.create!(tenant: "fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, removed_at: 1.day.ago)
    stub_ci(ci_passed, branch: change.branch)
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
    answer("head", "c" * 40)
    fake.join("files/tf-config/generated/ssh_keys").tap(&:mkpath).join("fleet.tfvars").write(Generated::DeployKeyFile.new(tenant: "fleet", public_key: public_key(:second)).content)
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    allow(SshKeyRemoval).to receive(:made_with!)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    expect(change.reload.state).to eq("applied"), lines(change.apply_run).last
    expect(SshKeyRemoval).to have_received(:made_with!).with(Instance.find_by!(name: "web-1"))
    expect(SshKey.deploy_of("fleet").used_at).to be_present
    expect(SshKey.deploy_of("fleet").spread(Instance.where(tenant: "fleet"))).to eq([ [ Instance.find_by!(name: "web-1") ], [] ])
  end

  describe "for the instances that are there" do
    let!(:old) { Instance.create!(tenant: "fleet", name: "old-1", address: "module.old-1", in_git: true, in_state: true, power_state: "on") }
    let!(:off) { Instance.create!(tenant: "fleet", name: "old-2", address: "module.old-2", in_git: true, in_state: true, power_state: "off") }

    def applied!(change)
      stub_ci(ci_passed, branch: change.branch)
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
      answer("head", "c" * 40)
      fake.join("files/tf-config/generated/ssh_keys").tap(&:mkpath).join("fleet.tfvars").write(Generated::DeployKeyFile.new(tenant: "fleet", public_key: public_key(:second)).content)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload.state).to eq("applied"), lines(change.apply_run).last
    end

    def nothing_planned = plan_json(JSON.parse(file_fixture("plan_fleet.json").read).merge("resource_changes" => [], "output_changes" => {}))

    it "changes nothing in Terraform, says who made the key and where it goes, and starts putting it there once applied", :records_steps do
      key = SshKey.make!(tenant:, public_key: public_key(:second), actor: operator)
      nothing_planned
      change = key.propose!(actor: operator)
      Runs::ProposeJob.perform_now(change.latest_run.id)
      expect(change.reload.state).to eq("waiting_for_approval"), lines(change.latest_run).last
      expect(tool_calls("git", "add").sole["args"]).to eq(%w[add -- tf-config/generated/ssh_keys/fleet.tfvars])
      expect(change.plan_summary["rows"]).to eq([ { "label" => "New deploy key", "value" => "fleet", "note" => "Made by #{operator.email}, 28 Dec 15:30 UTC, never used", "lines" => [ console_key(:second) ] },
                                                  { "label" => "Goes on", "value" => "old-1 and old-2", "note" => "old-2 is off: it goes on once it's back" } ])
      expect(change.plan_summary).to include("complete" => true, "nothing" => false, "effects" => [ { "level" => "note", "text" => "Whoever has it can do anything on them" } ])
      applied!(change)
      run = Run.find_by!(job_type: "ssh_keys")
      expect(run.parameters).to eq("tenant" => "fleet", "change_request" => change.id)
      expect(key.reload).to have_attributes(main_at: be_present, everywhere_at: be_present, put_by: change)
      expect(ChangeSteps.new(change).to_a.map { [ _1.label, _1.state ] }).to eq([ [ "Final checks", :done ], [ "Save the key", :done ], [ "Add the deploy key", :queued ] ])
      run.update_columns(state: "failed", failure_reason: "check_failed", finished_at: Time.current)
      again = Runs.put_owed_keys!(key)
      again.update_columns(state: "succeeded", started_at: Time.current, finished_at: Time.current)
      expect(ChangeSteps.new(ChangeRequest.find(change.id)).to_a.last.state).to eq(:done)
    end

    it "goes on them with the approval of a new instance too, but not a key that took its place since, and an apply stands without it" do
      proposed
      expect(change.puts_key_on).to eq(%w[old-1 old-2])
      Instance.create!(tenant: "fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, removed_at: 1.day.ago)
      allow(Runs).to receive(:put_keys!).and_raise(ActiveRecord::ConnectionTimeoutError)
      applied!(change)
      expect(SshKey.deploy_of("fleet").missing).to eq([ old, off ])
      expect(lines(change.apply_run)).to include("Couldn't start adding fleet's deploy key to its instances (ConnectionTimeoutError): Try again in the tenant's Settings starts it.")
      SshKey.deploy.update_all(fingerprint: console_key)
      log = instance_double(RunLog, console: nil)
      Runs::ApplyJob.new.tap { _1.instance_variable_set(:@run, change.apply_run) }.send(:put_deploy_key, change, log)
      expect(log).to have_received(:console).with("fleet's deploy key is another by now, so it goes on no other instance.")
    end

    it "names nothing more once it was approved for them, or for a key the console doesn't know" do
      SshKey.make!(tenant:, public_key: public_key(:second), actor: operator).update!(everywhere_at: Time.current, used_at: Time.current)
      expect(proposed && rows.map { _1["label"] }).to eq([ "SSH keys" ])
      expect(change.puts_key_on).to eq([])
    end
  end

  describe "removing it" do
    let!(:web) { Instance.create!(tenant: "fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on") }
    let!(:key) { SshKey.make!(tenant:, public_key: public_key(:second), actor: operator).tap { _1.update!(main_at: Time.current, used_at: Time.current, everywhere_at: Time.current) } }
    let(:file) { fake.join("files/tf-config/generated/ssh_keys").tap(&:mkpath).join("fleet.tfvars") }
    let(:other) { { "fingerprint" => console_key, "name" => "old", "tenant" => nil, "on" => "2026-12-01" } }

    before do
      file.write(Generated::DeployKeyFile.new(tenant: "fleet", public_key: public_key(:second)).content)
      fake.join("files/tf-config/generated/ssh_keys_removed.yml").write(Generated::RemovedKeysFile.new(keys: [ other ]).content)
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
      plan_json(JSON.parse(file_fixture("plan_fleet.json").read).merge("resource_changes" => [], "output_changes" => {}))
    end

    def remove!
      key.remove!(actor: operator, seen: key.removal_as) unless key.removing_at
      SshKeyRemoval.update_all(note: "Can't reach web-1") # its run tried
      SshKey.finish_removals!
      key.reload.removal_change
    end

    def propose!(change)
      Runs::ProposeJob.perform_now(change.latest_run.id)
      change.reload
    end

    it "leaves main by a pull request of its own that the code approved, with main's list of removed keys, once a run tried the instances", :records_steps do
      key.remove!(actor: operator, seen: key.removal_as)
      SshKey.finish_removals!
      expect(ChangeRequest.count).to eq(0) # its run hasn't got to them
      change = remove!
      expect([ ChangeTitle.new(change).now, change.paths ]).to eq([ "Remove fleet's deploy key", %w[tf-config/generated/ssh_keys/fleet.tfvars tf-config/generated/ssh_keys_removed.yml] ])
      SshKey.finish_removals!
      expect(ChangeRequest.count).to eq(1)
      expect(propose!(change)).to have_attributes(state: "applying", approved_by_label: operator.email), lines(change.latest_run).last
      expect(change.files.last["removed_keys"]["keys"]).to eq([ other, { "fingerprint" => console_key(:second), "name" => "fleet-deploy-key", "tenant" => "fleet", "on" => "2026-12-28" } ])
      expect(change.plan_summary).to include("rows" => [ include("label" => "Deploy key", "was" => "fleet", "gone" => true) ], "nothing" => false, "effects" => [ { "level" => "note", "text" => "Deploys with it stop working" } ])
      stub_ci(ci_passed, branch: change.branch)
      answer("head", "c" * 40)
      file.delete
      Runs::ApplyJob.perform_now(change.apply_run_id)
      expect(change.reload.state).to eq("applied"), lines(change.apply_run).last
      expect(ChangeSteps.new(change).to_a.map { [ _1.label, _1.state ] }).to eq([ [ "Final checks", :done ], [ "Take the key off the list", :done ] ])
      expect([ SshKey.deploy_of("fleet"), SshKeyRemoval.pending.count ]).to eq([ nil, 1 ]) # web-1 loses it later
    end

    it "is on no instance that is made from then on, whatever main has" do
      key.remove!(actor: operator, seen: key.removal_as)
      job = Runs::PlanJob.new
      workspace = Pathname(fake).tap { _1.join("repo").make_symlink(fake.join("files")) }
      expect(job.send(:deploy_key, workspace, "fleet")).to be_nil
      key.update!(removing_at: nil)
      expect(job.send(:deploy_key, workspace, "fleet")).to eq(public_key(:second))
    end

    def empty(**more) = JSON.parse(file_fixture("plan_fleet.json").read).merge("resource_changes" => [], "output_changes" => {}, **more.transform_keys(&:to_s))

    it "waits for an approval when its plan does anything at all" do
      marker = { "address" => "module.web-1.terraform_data.rebuild", "module_address" => "module.web-1", "mode" => "managed", "type" => "terraform_data", "name" => "rebuild", "change" => { "actions" => %w[create] } }
      moved = { "address" => "module.b.x.y", "previous_address" => "module.a.x.y", "mode" => "managed", "type" => "x", "name" => "y", "change" => { "actions" => %w[no-op] } }
      { "an update" => fleet_plan_with("web-1", "update"), "a rebuild marker" => empty(resource_changes: [ marker ]), "a record that moves" => empty(resource_changes: [ moved ]),
        "a failed check" => empty(checks: [ { "address" => { "to_display" => "check.x" }, "status" => "fail" } ]), "an output" => empty(output_changes: { "x" => { "actions" => %w[update] } }) }.each do |what, plan|
        ChangeRequest.delete_all
        SshKeyRemoval.delete_all
        key.reload.update!(removing_at: nil)
        plan_json(plan)
        expect(propose!(remove!).state).to eq("waiting_for_approval"), what
      end
      ChangeRequest.delete_all
      key.reload.update!(removing_at: nil)
      plan_json(empty(checks: [ { "address" => { "to_display" => "check.x" }, "status" => "pass" } ]))
      expect(propose!(remove!).state).to eq("applying")
    end

    it "is approved only by the code that was given for this key, this removal and by this person, within a day" do
      { "nobody's" => -> { key.reload.update!(removed_by: nil) }, "another person's" => -> { key.reload.update!(removed_by: create(:operator)) }, "another key's" => -> { key.reload.update_columns(fingerprint: console_key) },
        "an ended removal's" => -> { key.reload.update!(removing_at: nil) }, "a later removal's" => -> { key.reload.update!(removing_at: 1.minute.from_now) }, "an old one's" => -> { travel 2.days } }.each do |whose, after|
        ChangeRequest.delete_all
        SshKeyRemoval.delete_all
        key.reload.update_columns(removing_at: nil, fingerprint: console_key(:second))
        change = remove!
        after.()
        expect(propose!(change).state).to eq("waiting_for_approval"), whose
      end
    end

    it "ends with a reject: the key stays, nothing is still to lose it, and removing it takes another code" do
      plan_json(fleet_plan_with("web-1", "update"))
      change = propose!(remove!)
      expect(change.reject!(actor: operator)).to be(true)
      expect(key.reload).to have_attributes(removing_at: nil, removed_by: nil, everywhere_at: nil)
      expect(SshKeyRemoval.pending).to be_empty
      travel 20.days
      SshKey.finish_removals!
      OwedSshKeysJob.perform_now
      expect(ChangeRequest.count).to eq(1)
      expect { key.remove_again!(actor: operator) }.to raise_error(SshKey::Refused, /isn't waiting to be removed again/)
    end

    it "is done when its reject comes after the merge: the key is off main, and an instance that was off still loses it" do
      Instance.create!(tenant: "fleet", name: "off-1", address: "module.off-1", in_git: true, in_state: true, power_state: "off", ssh_keys: [ { "fingerprint" => console_key(:second), "kind" => "deploy" } ])
      change = remove!
      change.update_columns(state: "waiting_for_approval", merge_sha: "c" * 40, merged_at: Time.current, pr_number: 42)
      expect(change.reload.reject!(actor: operator)).to be(true)
      expect(SshKey.deploy_of("fleet")).to be_nil
      expect(SshKeyRemoval.pending.map { _1.instance.name }).to match_array(%w[off-1 web-1])
      expect(SshKey.files_for("fleet")).to eq([]) # so no later change writes it back
    end

    it "is done at once when main hasn't got the key any more, as after a merge whose answer was lost" do
      change = remove!
      file.delete
      expect(propose!(change)).to have_attributes(state: "applied", failure: nil, pr_number: nil), lines(change.latest_run).last
      expect(tool_calls("git", "add")).to be_empty
      expect([ SshKey.deploy_of("fleet"), SshKeyRemoval.pending.count ]).to eq([ nil, 1 ])
    end

    it "leaves its caller's transaction whole when there is one already, and takes the change's lock before the key's" do
      change = remove!
      SshKey.transaction do
        key.propose_removal!
        expect(ChangeRequest.count).to eq(1)
      end
      locks = []
      watch = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| locks << payload[:sql][/FROM "(\w+)"/, 1] if payload[:sql].include?("FOR UPDATE") }
      allow_any_instance_of(SshKey).to receive(:removal_allows?).and_wrap_original { |allows, *given| allows.call(*given).tap { locks << "asked" } }
      propose!(change)
      ActiveSupport::Notifications.unsubscribe(watch)
      expect(locks[..locks.index("asked")].last(3)).to eq(%w[change_requests ssh_keys asked])
    end

    it "holds up no other tenant's while it waits for him" do
      plan_json(fleet_plan_with("web-1", "update"))
      expect(propose!(remove!).state).to eq("waiting_for_approval")
      new_tenant!("shop", interface_identifier: "opt10", root_written: true)
      other = SshKey.create!(kind: "deploy", tenant: "shop", name: "shop", public_key:, fingerprint: console_key, main_at: Time.current)
      Instance.create!(tenant: "shop", name: "shop-1", address: "module.shop-1", in_git: true, in_state: true)
      other.remove!(actor: operator, seen: other.removal_as)
      SshKeyRemoval.update_all(note: "Can't reach shop-1")
      SshKey.finish_removals!
      expect(other.reload.removal_change).to be_present
    end

    it "is asked of an instance that was being made with it, whichever is done first" do
      late = Instance.create!(tenant: "fleet", name: "late-1", address: "module.late-1", in_git: true, in_state: true, ssh_keys: [ { "fingerprint" => console_key(:second), "kind" => "deploy" } ])
      key.remove!(actor: operator, seen: key.removal_as)
      SshKeyRemoval.where(instance: late).delete_all
      Run.where(job_type: "ssh_keys_remove").update_all(state: "succeeded", finished_at: Time.current)
      SshKeyRemoval.made_with!(late) # its apply ends while the key is being removed
      expect(SshKeyRemoval.pending.where(instance: late).sole.asked_by_label).to eq(operator.email)
      expect(Run.where(job_type: "ssh_keys_remove", state: "queued").sole.root).to eq("fleet")
      SshKeyRemoval.where(instance: late).delete_all
      SshKey.removed_from_main!(ChangeRequest.new(kind: "deploy_key", root: "fleet", files: [ { "delete" => "x" }, { "removed_keys" => {} } ]))
      expect(SshKeyRemoval.pending.where(instance: late).count).to eq(1)
      SshKeyRemoval.pending.update_all(done_at: Time.current)
      SshKeyRemoval.made_with!(late) # its apply ends after
      expect(SshKeyRemoval.pending.sole.instance).to eq(late)
      SshKeyRemoval.delete_all
      SshKeyRemoval.made_with!(late) # nobody asked for that key to go
      expect(SshKeyRemoval.count).to eq(0)
    end

    it "touches nothing on main that isn't that key, or isn't the console's" do
      file.write(Generated::DeployKeyFile.new(tenant: "fleet", public_key:).content)
      expect(propose!(remove!).failure).to include("main has another deploy key for fleet than the one that was removed: nothing was pushed")
      SshKey.finish_removals!
      expect(ChangeRequest.count).to eq(1) # one that failed isn't made again by itself
      fake.join("files/tf-config/generated/ssh_keys_removed.yml").write("removed: []\n")
      file.write(Generated::DeployKeyFile.new(tenant: "fleet", public_key: public_key(:second)).content)
      key.reload.remove_again!(actor: operator)
      expect(propose!(key.removal_change).failure).to include("ssh_keys_removed.yml isn't as the console wrote it")
    end

    it "isn't waited for longer than an hour, and a held tenant's is tried again" do
      key.remove!(actor: operator, seen: key.removal_as)
      allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "held")
      travel 2.hours
      SshKey.finish_removals!
      expect(ChangeRequest.count).to eq(0)
      allow(ChangeRequest).to receive(:propose!).and_call_original
      OwedSshKeysJob.perform_now
      expect(key.reload.removal_change).to be_present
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

    def propose!(change)
      Runs::ProposeJob.perform_now(change.latest_run.id)
      change.reload
    end

    it "joins main's own list, planned in every instance root, waits for an approval, then goes on the instances", :records_steps do
      change = propose!(SshKey.add!(name: "laptop-2", public_key: "#{added} jane@home", actor: operator))
      expect(change.state).to eq("waiting_for_approval"), lines(change.latest_run).last
      expect(change.roots).to eq(Tenants::Roots.vm)
      expect(tool_calls("terraform", "plan").size).to eq(change.roots.size)
      expect(tool_calls("terraform", "plan").first["args"].join(" ")).to include("generated/ssh_keys.tfvars")
      expect(change.files.first["personal_keys"]["lines"]).to eq([ laptop, "#{public_key} homelab-console-worker", "#{added} laptop-2" ])
      expect(change.plan_summary["rows"]).to eq([ { "label" => "New SSH key", "value" => "laptop-2", "lines" => [ Integrations::InstanceAccess.fingerprint(added) ] },
                                                  { "label" => "Goes on", "value" => "off-1 and web-1", "note" => "off-1 is off: it goes on once it's back" } ])
      expect(change.plan_summary).to include("nothing" => false, "effects" => [ { "level" => "note", "text" => "Whoever has it can do anything on every instance" } ])
      stub_ci(ci_passed, branch: change.branch)
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
      answer("head", "c" * 40)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload.state).to eq("applied"), lines(change.apply_run).last
      expect(SshKey.personal.last).to have_attributes(name: "laptop-2", public_key: added, everywhere_at: be_present, stranger: false, made_by_label: operator.email)
      expect(Run.where(job_type: "ssh_keys").pluck(:root)).to eq(%w[fleet])
      expect(ChangeSteps.new(change).to_a.map { [ _1.label, _1.state ] }).to eq([ [ "Final checks", :done ], [ "Save the key", :done ] ])
    end

    it "stands though its runs can't be started" do
      change = SshKey.add!(name: "laptop-2", public_key: added, actor: operator)
      change.update_columns(state: "applied")
      allow(Runs).to receive(:put_owed_keys!).and_raise(ActiveRecord::ConnectionTimeoutError)
      log = instance_double(RunLog, console: nil)
      Runs::ApplyJob.new.send(:put_personal_key, change, log)
      expect(log).to have_received(:console).with("Couldn't start adding the key to the instances (ConnectionTimeoutError): the daily run does.")
      expect(SshKey.personal.last.everywhere_at).to be_present
    end

    it "is refused when main has it, or a list that isn't the console's" do
      list.write(Generated::PersonalKeysFile.new(lines: [ laptop, "#{added} other" ]).content)
      change = propose!(SshKey.add!(name: "laptop-2", public_key: added, actor: operator))
      expect(change.failure).to include("main has that key already: nothing was pushed")
      list.write("admin_ssh_public_keys = []\n")
      change.update_columns(state: "rejected")
      expect(propose!(SshKey.add!(name: "laptop-2", public_key: added, actor: operator)).failure).to include("isn't as the console wrote it, so its keys can't be changed here").and include("Nothing was pushed")
    end

    it "takes no other shape" do
      [ [ { "personal_keys" => { "add" => nil, "roots" => [ "fleet" ], "lines" => [ laptop ] } } ], [ { "personal_keys" => { "add" => {}, "roots" => [], "lines" => [ laptop ] } } ] ].each do |files|
        expect(ChangeRequest.new(root: "network", kind: "ssh_key", title: "x", files:, **ChangeRequest.requested_by(operator)).tap(&:valid?).errors[:files]).to include("must add one key to the list of those on every instance")
      end
    end
  end
end
