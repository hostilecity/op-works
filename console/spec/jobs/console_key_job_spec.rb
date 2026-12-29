require "rails_helper"

# The console's new key, tried on the instances (ConsoleKeyRotation), against stand-ins for git, ansible-inventory and ansible-playbook.
RSpec.describe Runs::ConsoleKeyJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:old) { console_key }
  let(:new) { console_key(:second) }
  let(:rotation) do
    ConsoleKeyRotation.create!(state: "putting", old_public_key: public_key, old_fingerprint: old, new_public_key: public_key(:second), new_fingerprint: new, approved_by_id: operator.id,
                               new_box: CredentialBox.seal(VmAccessSupport.pair(:second).first, context: "integration:vm_access"))
  end
  let(:access) { Integration.for("vm_access") }

  def has(*fingerprints) = fingerprints.map { { "name" => "x", "fingerprint" => _1 } }

  def instance!(name, tenant: "shop", keys: has(old, new), **) = Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", console_key: old, ssh_keys: keys, ssh_keys_read_at: 1.day.ago, **)

  def answer(name, *keys, recap: "ok=6 changed=0 unreachable=0 failed=0")
    report = { part: 1, parts: 1, keys: keys.map { { fingerprint: _1, comment: "homelab-console-worker" } } }
    fake.join("play_#{name}.example.net").write("ok: [#{name}.example.net] => {\n    \"msg\": #{"OP_WORKS_SSH_KEYS #{report.to_json}".to_json}\n}\nPLAY RECAP ****\n#{name}.example.net : #{recap}\n")
  end

  def run!
    run = Runs.start!(job_type: "console_key", parameters: {}, actor: Audit::SYSTEM)
    described_class.perform_now(run.id)
    run.reload
  end

  before do
    %w[shop op-works].each { new_tenant!(_1, root_written: true) }
    infrastructure_app!("example/infra", actor: operator)
    vm_access!
    rotation
    hosts = { "web-1" => "shop", "db-1" => "shop", "console" => "op-works" }
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hosts.to_h { |name, tenant| [ "#{name}.example.net", { "instance_tenant" => tenant, "instance_name" => name } ] } } }.to_json)
    { "git" => %(case "$1" in (clone) mkdir -p "$8/ansible" ;; (rev-parse) echo "#{'a' * 40}" ;; esac), "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      "ansible-playbook" => %(cat "$ANSIBLE_PRIVATE_KEY_FILE" >> "#{fake}/keys"; echo "$* $ANSIBLE_SSH_ARGS" >> "#{fake}/plays"; cat "#{fake}/play_$3") }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("#{described_class}::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("#{described_class}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    %w[web-1 db-1 console].each { answer(_1, old, new) }
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  it "signs in with the new key alone on each, then makes it the console's and keeps the old one, sealed" do
    web, own = instance!("web-1", ssh_keys_note: "Can't reach web-1"), instance!("console", tenant: "op-works")
    run = run!
    expect(run).to have_attributes(state: "succeeded", summary: "The console signs in with its new key now. The old one goes once the console's database is backed up."), run.log_lines.pluck(:text).last
    secret = VmAccessSupport.pair(:second).first
    expect(fake.join("keys").read).to eq(secret * 2)
    expect(fake.join("plays").read.lines).to all(include("ssh_keys_only_read", "ControlMaster=no", "ControlPath=none", "IdentityAgent=none", "IdentitiesOnly=yes"))
    expect(secret.lines[1..-2].none? { |line| run.log_lines.pluck(:text).any? { _1.include?(line.strip) } }).to be(true)
    expect(rotation.reload).to have_attributes(state: "switched", new_box: nil, confirmed: contain_exactly(web.id, own.id), note: nil)
    expect(CredentialBox.open(rotation.old_box, context: "integration:vm_access")).to eq(VmAccessSupport.pair(:first).first)
    expect([ access.credential, Integrations::InstanceAccess.current, access.status ]).to eq([ secret, new, :passed ])
    expect([ web.reload.console_key, web.ssh_keys_note, Integrations::InstanceAccess.with_earlier_key.to_a ]).to eq([ new, nil, [] ])
    expect(ConsoleKeyRotationJob).to have_been_enqueued
  end

  it "keeps the old key while one didn't let the new one in, says why, and forgets that it once did" do
    web, db = instance!("web-1"), instance!("db-1")
    rotation.update!(confirmed: [ web.id, db.id ])
    answer("db-1", old, new, recap: "ok=0 changed=0 unreachable=1 failed=0")
    expect(run!.state).to eq("failed")
    expect(rotation.reload).to have_attributes(state: "putting", confirmed: [ web.id ], next_try_at: be_within(5.seconds).of(1.hour.from_now), note: /db-1/)
    expect([ db.reload.ssh_keys_note.present?, Integrations::InstanceAccess.current, access.credential ]).to eq([ true, old, VmAccessSupport.pair(:first).first ])
    answer("db-1", old)
    expect(run!.state).to eq("failed")
    expect(db.reload.ssh_keys_note).to eq("It doesn't report the console's new key")
  end

  it "keeps the old key while one is off, and while a change is being applied that may make an instance without the new one" do
    instance!("web-1")
    off = instance!("db-1", keys: has(old), power_state: "off")
    rotation.update!(next_try_at: 1.minute.from_now)
    expect(run!.summary).to eq("The console signed in with its new key where that is. db-1 doesn't have it yet.")
    expect(rotation.reload).to have_attributes(state: "putting", next_try_at: nil)
    off.update!(power_state: "on", ssh_keys: has(old, new))
    apply = Run.create!(job_type: "apply", parameters: {}, root: "shop", state: "running", **Run.starter_columns(Audit::SYSTEM))
    expect(run!.summary).to eq("The new key works everywhere. The console switches to it once the changes that are being applied are done.")
    apply.update!(state: "succeeded")
    run!
    expect(rotation.reload.state).to eq("switched")
  end

  it "switches nothing when Instance access has another key by then, or the new one doesn't pass its test" do
    instance!("web-1")
    Integration.where(provider: "vm_access").update_all(credential_box: CredentialBox.seal(VmAccessSupport.pair(:third).first, context: "integration:vm_access"))
    expect(run!.state).to eq("failed")
    expect(rotation.reload).to have_attributes(state: "putting", note: /Instance access has another key than the one this rotation began with/)
    Integration.where(provider: "vm_access").update_all(credential_box: CredentialBox.seal(VmAccessSupport.pair(:first).first, context: "integration:vm_access"))
    expect { rotation.switch!(results: [ { "ok" => false, "text" => "no" } ]) }.to raise_error(Runs::Failure, /didn't pass/)
    rotation.update!(confirmed: [])
    expect { rotation.switch!(results: [ { "ok" => true, "text" => "yes" } ]) }.to raise_error(Runs::Failure, /web-1 hasn't let the new key in yet/)
    rotation.update!(state: "stopping")
    expect { rotation.switch!(results: [ { "ok" => true, "text" => "yes" } ]) }.to raise_error(Runs::Failure, /was stopped meanwhile/)
  end

  it "does nothing without a rotation, and says so when this worker can't open the key or stops on an error" do
    instance!("web-1")
    rotation.update!(new_box: "nothing")
    expect(run!.state).to eq("failed")
    expect(rotation.reload.note).to eq("This worker can't open the new key")
    rotation.update!(new_box: CredentialBox.seal(VmAccessSupport.pair(:second).first, context: "integration:vm_access"))
    allow_any_instance_of(described_class).to receive(:ansible_host).and_raise(TypeError)
    run!
    expect(rotation.reload.note).to eq("The run that signs in with the new key stopped on an unexpected error")
    allow_any_instance_of(described_class).to receive(:ansible_host).and_raise(Runs::Ended)
    rotation.update!(note: nil)
    run!
    expect(rotation.reload).to have_attributes(note: nil, state: "putting")
    rotation.update!(state: "stopped")
    expect(run!.summary).to eq("No key is being rotated.")
  end
end
