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
    fake.join("files/tf-config/generated/ssh_keys.tfvars").write(Generated::PersonalKeysFile.new(lines: [ laptop ]).content)
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    plans(given)
  end

  # Asked for after main's list was in one file.
  def add!(**) = SshKey.transaction { SshKey.addable! && SshKey.add!(**) }

  def plans(keys)
    json = fleet_plan_with("web-1", "create")
    vm = json["resource_changes"].find { _1["address"] == "module.web-1.vsphere_virtual_machine.this" }
    vm.merge!("mode" => "managed", "type" => "vsphere_virtual_machine")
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
  end

  # A first boot gives an instance every key that main lists.
  describe "while main lists a key that nobody added here" do
    let(:other) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "n" * 32 ].pack("Na*Na*") ].pack('m0')}" }
    let!(:known) { SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop)) }

    def listed!(*lines) = fake.join("files/tf-config/generated/ssh_keys.tfvars").write(Generated::PersonalKeysFile.new(lines:).content)

    it "makes no instance, and does again once the key is kept" do
      listed!(laptop, "#{other} who")
      expect(proposed).to have_attributes(state: "failed", plan_again?: true, failure: "the plan would make module.web-1.vsphere_virtual_machine.this, and main lists a key that nobody added in this console (who): look at it in Settings, SSH keys. Nothing was changed")
      row = SshKey.create!(kind: "personal", name: "who", public_key: other, fingerprint: Integrations::InstanceAccess.fingerprint(other), stranger: true)
      row.known!(actor: operator)
      again = ChangeRequest.propose!(root: "fleet", title: "Request web-1", files: [ write ], actor: operator)
      Runs::ProposeJob.perform_now(again.latest_run.id)
      expect(again.reload.failure).to be_nil
    end

    it "can't be approved, nor merged when it was before the key came" do
      expect(proposed.state).to eq("waiting_for_approval")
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
      adding = add!(name: "laptop-2", public_key: other, actor: operator)
      Runs::ProposeJob.perform_now(adding.latest_run.id)
      expect(adding.reload).to have_attributes(state: "waiting_for_approval", failure: nil)
    end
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
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    expect(change.reload.state).to eq("applied"), lines(change.apply_run).last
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
      change = propose!(add!(name: "laptop-2", public_key: "#{added} jane@home", actor: operator))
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
      change = propose!(add!(name: "laptop-2", public_key: added, actor: operator))
      expect(change.failure).to include("main has that key already: nothing was pushed")
      list.write("admin_ssh_public_keys = []\n")
      change.update_columns(state: "rejected")
      expect(propose!(add!(name: "laptop-2", public_key: added, actor: operator)).failure).to include("isn't as the console wrote it, so nobody knows which keys belong on the instances").and include("Nothing was pushed")
    end

    it "waits until shared.tfvars has no list of its own, which the console can't write" do
      fake.join("files/tf-config/shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{public_key} homelab-console-worker\",\n]\n")
      change = propose!(add!(name: "laptop-2", public_key: added, actor: operator))
      expect(change.failure).to eq("tf-config/shared.tfvars still lists the keys too, for the console's last release: take the list out there first. Nothing was pushed")
      expect(change.pr_number).to be_nil
    end

    it "plans nothing with a list that isn't the console's" do
      list.write("admin_ssh_public_keys = []\n")
      change = SshKey.make!(tenant: Tenant.find_by!(key: "fleet"), public_key: public_key(:second), actor: operator, replaces: SshKey.deploy_of("fleet")&.fingerprint).propose!(actor: operator)
      expect(propose!(change).failure).to eq("tf-config/generated/ssh_keys.tfvars isn't as the console wrote it, so nobody knows which keys belong on the instances. Put it back as it was in a pull request. Nothing was planned")
      expect(tool_calls("terraform", "plan")).to be_empty
    end

    it "takes no other shape" do
      [ [ { "personal_keys" => { "add" => nil, "roots" => [ "fleet" ], "lines" => [ laptop ] } } ], [ { "personal_keys" => { "add" => {}, "roots" => [], "lines" => [ laptop ] } } ] ].each do |files|
        expect(ChangeRequest.new(root: "network", kind: "ssh_key", title: "x", files:, **ChangeRequest.requested_by(operator)).tap(&:valid?).errors[:files]).to include("must add one key to the list of those on every instance")
      end
    end
  end
end
