require "rails_helper"

# Rotating the console's own SSH key (SSH-KEYS), step by step. What signs in is spec/jobs/console_key_job_spec.rb's.
RSpec.describe ConsoleKeyRotation do
  let(:operator) { create(:operator) }
  let(:old) { console_key }
  let(:new) { console_key(:second) }
  let(:access) { Integration.for("vm_access") }

  before do
    OperatorAllowlistEntry.create!(email: operator.email)
    %w[shop op-works].each { new_tenant!(_1, root_written: true) }
  end

  let!(:web) { instance!("web-1", old) }
  let!(:own) { instance!("console", old, tenant: "op-works") }

  before do
    vm_access!
    SshKey.transaction { SshKey.addable! && SshKey.taken!([]) }
    InstanceService.create!(tenant: "op-works", name: "console", state: "generated", services: { "postgres" => {}, "backup_agent" => { "method" => "pg_dump", "databases" => [ database ] } }, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def database = described_class.connection.current_database

  def has(*fingerprints) = fingerprints.map { { "name" => "x", "fingerprint" => _1 } }

  def instance!(name, *keys, tenant: "shop", **) = Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", console_key: old, ssh_keys: has(*keys), ssh_keys_read_at: Time.current, **)

  def rotation!(state = "putting", **) = described_class.create!(state:, old_public_key: public_key, old_fingerprint: old, new_public_key: public_key(:second), new_fingerprint: new, approved_by_id: operator.id, new_box: CredentialBox.seal("new", context: "integration:vm_access"), change_request_id: change!.id, **)

  def change!(state = "applied", **) = ChangeRequest.create!(root: "network", kind: "ssh_key", title: "x", state:, approved_plan_hash: "a" * 64, files: [ { "personal_keys" => { "add" => { "name" => "homelab-console-worker", "console" => true, "rotates" => old, "public_key" => public_key(:second) }, "roots" => [ "shop" ], "lines" => [ "#{public_key} x" ] } } ], **ChangeRequest.requested_by(operator), **)

  def check!(state = "ok", at: Time.current, details: { database => {} }, **) = BackupCheck.create!(tenant: "op-works", name: "console", kind: "status", backup_method: "pg_dump", state:, checked_at: at, last_backup_at: at, details:, **)

  def runs(type) = Run.where(job_type: type).order(:id)

  # As if the console had switched to it.
  def switched!(**)
    access.update!(check_results: [ { "ok" => true, "text" => "Its public key: #{public_key(:second)}" } ])
    [ web, own ].each { _1.update!(ssh_keys: has(old, new)) }
    SshKey.console_seen!(old)
    rotation!("switched", old_box: "old", switched_at: 1.hour.ago, confirmed: [ web.id, own.id ], **)
  end

  def ended!(run, state = "succeeded", **) = run.update!(state:, started_at: 10.minutes.ago, finished_at: 5.minutes.ago, **)

  describe "whether it can be rotated" do
    it "waits for a backup of the console's own database that succeeded" do
      expect(described_class.refusal).to eq("Waits for the first backup of the console's database")
      { "waiting" => "Waits for the first backup of the console's database", "problem" => "The last backup check of the console's database didn't pass", "failed" => "The last backup check of the console's database didn't pass", "ok" => nil }.each do |state, said|
        check!(state)
        expect(described_class.refusal).to eq(said)
      end
      check!(details: { "another" => {} })
      expect(described_class.refusal).to eq("The last backup check of the console's database didn't pass")
      check!(details: {}).update!(backup_method: "pgbackrest")
      expect(described_class.refusal).to be_nil
      InstanceService.update_all(services: { "postgres" => {} })
      expect(described_class.refusal).to eq("Set up a backup of the console's database first")
      own.destroy
      expect(described_class.refusal).to eq("Set up a backup of the console's database first")
      web.destroy
      expect(described_class.refusal).to eq("There is no instance yet")
      access.update!(last_check_state: "failed")
      expect(described_class.refusal).to eq("Test Instance access in Settings, Integrations first")
    end

    it "is asked for once, not beside another change of the keys, and never by a request from a page of before" do
      expect { described_class.start!(actor: operator) }.to raise_error(SshKey::Refused, /Waits for the first backup/)
      check!
      other = change!("waiting_for_approval", plan_hash: "a" * 64)
      expect { described_class.start!(actor: operator) }.to raise_error(SshKey::Refused, "Change ##{other.id} changes these keys already. Finish or reject it first")
      other.update_columns(state: "rejected")
      change = described_class.start!(actor: operator)
      expect(described_class.current).to have_attributes(state: "asked", old_fingerprint: old, new_box: nil, change_request_id: change.id)
      expect { described_class.start!(actor: operator) }.to raise_error(SshKey::Refused, "Its key is being rotated")
      described_class.delete_all
      allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "held")
      change.update_columns(state: "rejected")
      expect { described_class.start!(actor: operator) }.to raise_error(SshKey::Refused, "held")
      allow(SshKey).to receive(:addable?).and_return(false)
      expect { described_class.start!(actor: operator) }.to raise_error(SshKey::Refused, "No key can be changed yet")
    end
  end

  it "makes no pair when ssh-keygen can't" do
    allow(Open3).to receive(:capture2e).and_return([ "", instance_double(Process::Status, success?: false) ])
    expect { described_class.pair }.to raise_error(Runs::Failure, /couldn't make a key/)
  end

  it "keeps Instance access as it is while it goes on" do
    rotation = rotation!
    expect { access.change!(settings: { user: "engineer" }, secret: VmAccessSupport.pair(:third).first, actor: operator) }.to raise_error(Integrations::Invalid) { |e| expect(e.errors.values).to eq([ "can't be changed while it is being rotated" ]) }
    rotation.update!(state: "stopped")
    expect(access.change!(settings: { user: "engineer" }, secret: VmAccessSupport.pair(:third).first, actor: operator)).to be(true)
  end

  describe "while the new key goes on the instances" do
    it "starts when its change is applied, puts it on the console's own instance last, then has the worker sign in" do
      rotation = rotation!("asked", approved_by_id: nil)
      rotation.change.update_columns(approved_by_label: operator.email)
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "putting", approved_by_id: operator.id)
      expect([ runs("ssh_keys").pluck(:root), SshKey.owed("op-works") ]).to eq([ [ "shop" ], [] ])
      web.update!(ssh_keys: has(old, new))
      runs("ssh_keys").update_all(state: "succeeded")
      described_class.go_on!
      expect([ runs("ssh_keys").pluck(:root), runs("console_key").count ]).to eq([ %w[shop op-works], 1 ])
      runs("console_key").each { _1.update!(state: "succeeded") }
      described_class.go_on!
      expect(runs("console_key").count).to eq(1) # it has just been tried
      rotation.reload.update!(next_try_at: nil, confirmed: [ web.id ])
      described_class.go_on!
      expect(runs("console_key").count).to eq(1) # nothing new to try
      own.update!(ssh_keys: has(old, new))
      described_class.go_on!
      expect(runs("console_key").count).to eq(2)
      described_class.go_on!
      expect(runs("console_key").count).to eq(2)
    end

    it "goes on to the console's own when another can't be reached, and puts it on one that was off once that is on" do
      rotation!
      web.update!(ssh_keys_note: "Can't reach web-1")
      expect(SshKey.owed("op-works")).to eq([ own ])
      own.update!(ssh_keys: has(old, new))
      described_class.go_on!
      expect(runs("ssh_keys").count).to eq(0) # tried once a day
      web.update!(ssh_keys_note: Runs::SshKeysJob::OFF)
      2.times { described_class.go_on! }
      expect(runs("ssh_keys").pluck(:root)).to eq([ "shop" ])
    end

    it "gives an instance that is made meanwhile both keys, and calls neither a stranger's" do
      lines = [ "#{public_key} homelab-console-worker", "#{public_key(:second)} homelab-console-worker" ]
      rotation = rotation!
      key = Runs::ConsoleKey.new(VmAccessSupport.pair(:first).first)
      file = Pathname(Dir.mktmpdir).join("keys.tfvars").tap { _1.write("admin_ssh_public_keys = #{lines.to_json}\n") }
      expect([ key.arguments([ file ]), SshKey.unknown(lines) ]).to eq([ [], nil ])
      expect { SshKey.add!(name: "x", public_key: public_key(:second), actor: operator) }.to raise_error(SshKey::Refused, "That is the console's own key")
      rotation.delete
      switched!
      expect(SshKey.without_earlier(lines)).to eq(lines) # a console restored from before the switch still gets in there
      described_class.update_all(state: "clearing")
      expect(SshKey.without_earlier(lines)).to eq(lines.last(1))
    end

    it "waits for one that has been off since before the console kept when it signed in, until he goes on without it" do
      old_one = instance!("old-1", power_state: "off").tap { _1.update!(console_key: nil, ssh_keys: nil, ssh_keys_read_at: nil) }
      [ web, own ].each { _1.update!(ssh_keys: has(old, new)) }
      rotation = rotation!(confirmed: [ web.id, own.id ])
      expect([ rotation.unconfirmed, rotation.without ]).to eq([ [ old_one ], [ old_one ] ])
      described_class.go_on!
      expect(runs("console_key").count).to eq(0)
      expect { rotation.switch!(results: [ { "ok" => true, "text" => "yes" } ]) }.to raise_error(Runs::Failure, /old-1 hasn't let the new key in yet/)
      rotation.finish_without!(actor: operator, seen: rotation.without_as)
      expect([ rotation.given_up, runs("console_key").count ]).to eq([ [ old_one.id ], 1 ])
    end

    it "takes no earlier sign-in for one that hasn't got the key any more" do
      [ web, own ].each { _1.update!(ssh_keys: has(old, new)) }
      rotation = rotation!(confirmed: [ web.id, own.id ])
      web.update!(ssh_keys: has(old)) # a read after its snapshot was restored
      expect(rotation.unconfirmed).to eq([ web ])
      expect { rotation.switch!(results: [ { "ok" => true, "text" => "yes" } ]) }.to raise_error(Runs::Failure, /web-1 hasn't let the new key in yet/)
      expect(access.credential).to eq(VmAccessSupport.pair(:first).first)
    end
  end

  describe "going on without an instance" do
    let!(:rotation) { rotation!(confirmed: [ own.id ]) }

    before do
      own.update!(ssh_keys: has(old, new))
      web.update!(power_state: "off")
    end

    it "is offered only when every other one let the new key in and nothing is being tried" do
      expect(rotation.without).to eq([ web ])
      run = Run.create!(job_type: "ssh_keys", root: "shop", state: "queued", parameters: {}, **Run.starter_columns(Audit::SYSTEM))
      expect(rotation.without).to eq([])
      run.destroy
      web.update!(power_state: "on")
      expect(rotation.without).to eq([])
      web.update!(ssh_keys_note: "Can't reach web-1")
      expect(rotation.without).to eq([ web ])
      rotation.update!(confirmed: [])
      expect(rotation.without).to eq([])
      rotation.update!(confirmed: [ web.id ])
      web.update!(ssh_keys: has(old, new))
      own.update!(power_state: "off")
      expect(rotation.unconfirmed).to eq([ own ])
      expect(rotation.without).to eq([]) # its backup comes next
    end

    it "takes the code for those that were shown alone, then goes on without them for good" do
      expect { rotation.finish_without!(actor: operator, seen: "x") }.to raise_error(SshKey::Refused, /others by now/)
      rotation.finish_without!(actor: operator, seen: rotation.without_as)
      expect([ rotation.given_up, rotation.unconfirmed, runs("console_key").count, described_class.left_out ]).to eq([ [ web.id ], [], 1, [] ])
      expect(AuditEvent.last(2).map(&:action)).to include("console_key.finished_without")
      rotation.update!(state: "finished")
      access.update!(check_results: [ { "ok" => true, "text" => "Its public key: #{public_key(:second)}" } ])
      RemovedSshKey.create!(fingerprint: old, name: "Console's old key", removed_on: Date.current)
      expect([ described_class.left_out, SshKey.owed("shop") ]).to eq([ [ web ], [] ])
      web.update!(ssh_keys: has(old, new)) # he added it by hand
      expect([ described_class.left_out, SshKey.owed("shop") ]).to eq([ [], [ web ] ])
      access.update!(last_check_state: "failed")
      expect(described_class.left_out).to eq([])
    end
  end

  describe "after the switch" do
    it "backs the console's database up, and keeps the old key until a backup from after it passed its check" do
      check!(at: 30.minutes.ago) # the timer's, which may have begun before the switch
      rotation = switched!
      described_class.go_on!
      run = rotation.reload.backup_run
      expect([ run.job_type, run.parameters["instance"], rotation.state ]).to eq(%w[backup_now console switched])
      described_class.go_on!
      expect(runs("backup_now").count).to eq(1)
      ended!(run)
      2.times { described_class.go_on! }
      expect([ runs("backup_check").count, rotation.reload.state ]).to eq([ 1, "switched" ])
      check!(at: Time.current)
      expect(rotation.old_box).to eq("old")
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "clearing", old_box: "old")
      expect(runs("ssh_keys").pluck(:root)).to eq([ "shop" ]) # the console's own comes last
      removal = rotation.removal_change
      expect(removal.files.first["personal_keys"]["remove"]).to eq("fingerprint" => old, "name" => "Console's old key", "console" => true)
      expect([ described_class.removal_allows(removal), described_class.going ]).to eq([ operator, { old => "Console's old key" } ])
    end

    it "keeps both keys when the backup or its check fails, says why, and takes another a day later or when he says so" do
      rotation = switched!
      described_class.go_on!
      ended!(rotation.reload.backup_run, "failed", failure_reason: "check_failed")
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "switched", old_box: "old", note: /\AThe backup failed: /, next_try_at: be_within(5.seconds).of(1.day.from_now))
      described_class.go_on!
      expect(runs("backup_now").count).to eq(1)
      rotation.try_again!
      expect([ runs("backup_now").count, rotation.reload.note ]).to eq([ 2, nil ])
      ended!(rotation.backup_run)
      check!("problem", problems: [ "console has no dump in the bucket yet." ])
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "switched", note: "The backup didn't pass its check: console has no dump in the bucket yet")
      rotation.try_again!
      ended!(rotation.reload.backup_run)
      check!.update!(last_backup_at: 1.day.ago)
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "switched", note: "The backup didn't pass its check")
    end

    it "waits while a run from before still signs in with the old key, or an instance has no new one" do
      rotation = switched!
      described_class.go_on!
      ended!(rotation.reload.backup_run)
      check!
      before = Run.create!(job_type: "volumes", root: "shop", state: "running", started_at: 2.hours.ago, parameters: {}, **Run.starter_columns(Audit::SYSTEM))
      described_class.go_on!
      expect(rotation.reload.state).to eq("switched")
      before.update!(state: "succeeded")
      web.update!(ssh_keys: has(old))
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "switched", note: "web-1 doesn't have the new key")
      rotation.reload.update!(next_try_at: nil)
      web.update!(ssh_keys: has(old, new))
      described_class.go_on!
      expect(rotation.reload.state).to eq("clearing")
    end

    it "starts no backup while the instance reboots, or is unknown, and none beside another" do
      rotation = switched!
      allow(Runs).to receive(:back_up_now!).and_return(nil)
      described_class.go_on!
      expect(rotation.reload).to have_attributes(backup_run_id: nil, note: nil)
      allow(Runs).to receive(:back_up_now!).and_raise(Runs::Rebooting, "console is rebooting")
      described_class.go_on!
      expect(rotation.reload).to have_attributes(note: "console is rebooting", next_try_at: be_within(5.seconds).of(10.minutes.from_now))
      rotation.reload.update!(next_try_at: nil)
      own.update!(in_state: false)
      described_class.go_on!
      expect(rotation.reload.note).to eq("The console's own instance isn't among those it knows")
    end

    it "deletes the old private half only once it is off main and off every instance that is on" do
      rotation = switched!
      rotation.update!(state: "clearing")
      described_class.go_on!
      removal = rotation.reload.removal_change
      described_class.go_on!
      expect([ ChangeRequest.where(kind: "ssh_key").count, rotation.reload.state ]).to eq([ 2, "clearing" ])
      removal.update_columns(state: "applied")
      described_class.go_on!
      expect([ rotation.reload.old_box, runs("ssh_keys").pluck(:root) ]).to eq([ "old", [ "shop" ] ])
      runs("ssh_keys").update_all(state: "succeeded")
      web.update!(ssh_keys: has(new))
      described_class.go_on!
      expect([ rotation.reload.state, runs("ssh_keys").pluck(:root) ]).to eq([ "clearing", %w[shop op-works] ])
      own.update!(ssh_keys: has(new))
      web.update!(ssh_keys: has(old))
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "clearing", old_box: "old", note: "web-1 doesn't have the new key")
      rotation.reload.update!(next_try_at: nil)
      web.update!(ssh_keys: has(new, old))
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "clearing", note: nil) # that is over, and it still has the old one
      web.update!(ssh_keys: has(new, old), power_state: "off") # it has the new one, and loses the old one when it is back
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "finished", old_box: nil, new_box: nil, note: nil)
      expect([ described_class.current, described_class.go_on!, rotation.go_on! ]).to eq([ nil, nil, nil ])
    end

    it "says so when the change that takes it off main was rejected, waits behind another's, and makes a new one when he says so" do
      rotation = switched!
      rotation.update!(state: "clearing")
      other = change!("waiting_for_approval", plan_hash: "a" * 64)
      described_class.go_on!
      expect(rotation.reload.removal_change_id).to be_nil
      other.update_columns(state: "rejected")
      described_class.go_on!
      removal = rotation.reload.removal_change
      removal.update_columns(state: "waiting_for_approval", plan_hash: "a" * 64)
      removal.reload.reject!(actor: operator)
      expect(rotation.reload).to have_attributes(state: "clearing", old_box: "old", note: "The change that takes it off main was rejected")
      rotation.try_again!
      expect(rotation.reload).to have_attributes(removal_change_id: removal.id, note: "The change that takes it off main was rejected") # that needs a new code
      travel 2.weeks
      rotation.remove_again!(actor: operator)
      expect(rotation.reload).to have_attributes(note: nil, removal_change_id: be > removal.id, approved_at: be_within(1.second).of(Time.current))
      expect { rotation.remove_again!(actor: operator) }.not_to(change { rotation.reload.removal_change_id })
      travel 2.weeks # an instance was off
      expect(described_class.removal_allows(rotation.removal_change)).to eq(operator)
      expect(described_class.removal_allows(removal)).to be_nil
      OperatorAllowlistEntry.delete_all
      expect(described_class.removal_allows(rotation.removal_change)).to be_nil
      described_class.where(id: rotation.id).update_all(removal_change_id: nil)
      allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "held")
      described_class.go_on!
      ChangeRequest.where(state: "proposing").update_all(state: "rejected")
      described_class.go_on!
      expect(rotation.reload.note).to eq("held")
      described_class.where(id: rotation.id).update_all(next_try_at: nil, approved_by_id: 0)
      described_class.go_on!
      expect(rotation.reload.note).to eq("Nobody's approval stands for taking it off main")
    end
  end

  describe "stopping it" do
    it "deletes the new private half at once, and takes that key off again" do
      rotation = rotation!
      web.update!(ssh_keys: has(old, new))
      rotation.stop!(actor: operator)
      expect(rotation).to have_attributes(state: "stopping", new_box: nil)
      expect([ described_class.going, runs("ssh_keys").pluck(:root), access.credential ]).to eq([ { new => "Console's new key" }, [ "shop" ], VmAccessSupport.pair(:first).first ])
      expect(rotation.removal_change.files.first["personal_keys"].values_at("remove", "lines")).to eq([ { "fingerprint" => new, "name" => "Console's new key", "console" => true }, [ "#{public_key} homelab-console-worker" ] ])
      expect(described_class.removal_allows(rotation.removal_change)).to eq(operator)
      travel 25.hours do
        expect(described_class.removal_allows(rotation.removal_change)).to be_nil # the code was for a day
      end
      rotation.removal_change.update_columns(state: "applied")
      web.update!(ssh_keys: has(old))
      described_class.go_on!
      expect(rotation.reload.state).to eq("stopped")
    end

    it "can't be once the new key is the console's" do
      expect { switched!.stop!(actor: operator) }.to raise_error(SshKey::Refused, /can only be finished/)
    end

    it "takes the new key off main too, with an approval of its own, when its change was rejected after its merge" do
      rotation = rotation!("asked", approved_by_id: nil)
      rotation.change.update_columns(state: "rejected", merge_sha: "c" * 40)
      described_class.go_on!
      expect(rotation.reload).to have_attributes(state: "stopping", new_box: nil)
      expect(described_class.removal_allows(rotation.removal_change)).to be_nil
    end
  end
end
