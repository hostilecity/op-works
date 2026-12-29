require "rails_helper"

# A tenant's deploy key on its instances that exist (SSH-KEYS), against stand-ins for git, ansible-inventory and ansible-playbook.
# What the script does on an instance is ansible/tests/test_ssh_keys.py's, and real_ssh_keys.py's with OpenSSH and systemd.
RSpec.describe Runs::SshKeysJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:laptop) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "a" * 32 ].pack("Na*Na*") ].pack('m0')} laptop" }
  let(:token) { "0123456789abcdef" * 2 }
  let!(:tenant) { new_tenant!("shop", root_written: true, deploy_key_not_needed: false) }
  let!(:key) { SshKey.make!(tenant:, public_key: public_key(:second), actor: operator).tap { _1.update!(main_at: Time.current, everywhere_at: Time.current) } }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def plays = calls.select { _1["tool"] == "ansible-playbook" }.map { _1["args"] }

  def lines(run) = run.log_lines.pluck(:text)

  def instance!(name, **) = Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", **)

  def listed(*keys) = keys.map { |line| { fingerprint: Integrations::InstanceAccess.fingerprint(line), comment: line.split(" ", 3)[2].to_s } }

  # What a step's play prints for a host. said: its report, the parts of one, or nil for none.
  def answer(host, step, said, recap: "ok=6 changed=1 unreachable=0 failed=0", error: nil)
    parts = said.is_a?(Array) ? said : [ said.is_a?(Hash) ? { part: 1, parts: 1, **said } : said ].compact
    message = parts.map { |part| "ok: [#{host}.example.net] => (item=a part of the report) => {\n    \"msg\": #{"OP_WORKS_SSH_KEYS #{part.is_a?(String) ? part : part.to_json}".to_json}\n}\n" }.join
    fake.join("play_#{host}.example.net_#{step}").write("#{message}#{error}PLAY RECAP ****\n#{host}.example.net : #{recap}\n")
  end

  def good(host)
    keys = listed("#{public_key} homelab-console-worker", laptop, "#{public_key(:second)} shop-deploy-key", "#{laptop.sub('YWFh', 'YmJi').split.first(2).join(' ')} by hand")
    answer(host, "put", { changed: true, token:, keys: })
    answer(host, "keep", { changed: true, token:, keys: })
  end

  def on_main(text) = fake.join("shop.tfvars").write(text)

  def run!(**)
    run = Runs.put_keys!(tenant: "shop", actor: operator, **)
    described_class.perform_now(run.id)
    run.reload
  end

  before do
    infrastructure_app!("example/infra", actor: operator)
    vm_access!
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => %w[web-1 db-1].to_h { [ "#{_1}.example.net", { "instance_tenant" => "shop", "instance_name" => _1 } ] } } }.to_json)
    fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n]\n")
    on_main(Generated::DeployKeyFile.new(tenant: "shop", public_key: public_key(:second)).content)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], ssh: ENV["ANSIBLE_SSH_ARGS"], vars: ARGV.last.start_with?("@") ? JSON.parse(File.read(ARGV.last[1..])) : nil }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => <<~PLAY }.each do |tool, body|
      case "$1" in
        clone)
          mkdir -p "$8/ansible" "$8/tf-config/tenants/shop" "$8/tf-config/generated/ssh_keys"
          cp "#{fake}/shared.tfvars" "$8/tf-config/"
          [ -f "#{fake}/ssh_keys_removed.yml" ] && cp "#{fake}/ssh_keys_removed.yml" "$8/tf-config/generated/"
          [ -f "#{fake}/shop.tfvars" ] && cp "#{fake}/shop.tfvars" "$8/tf-config/generated/ssh_keys/" ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
      true
    SH
      case "$*" in *ssh_keys_keep*) step=keep ;; *ssh_keys_only_read*) step=read ;; *) step=put ;; esac
      cat "#{fake}/play_$3_$step"
    PLAY
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("#{described_class}::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("#{described_class}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  it "adds what main lists, the console's own and the tenant's, then keeps it by a connection of its own, and records what opens it" do
    web = instance!("web-1", ssh_keys_note: "Can't reach web-1")
    good("web-1")
    run = run!
    expect(run).to have_attributes(state: "succeeded", summary: "The deploy key is on web-1 now."), lines(run).last
    put, keep = plays
    expect(put.first(3)).to eq([ "ssh_keys.yml", "--limit", "web-1.example.net" ])
    expect(JSON.parse(put[4])).to eq("ssh_keys_user" => "engineer", "ssh_keys_wanted" => [ laptop, "#{public_key} homelab-console-worker", "#{public_key(:second)} shop-deploy-key" ])
    expect(JSON.parse(keep[4])).to eq("ssh_keys_keep" => token)
    first, second = calls.select { _1["tool"] == "ansible-playbook" }
    [ first["ssh"], first["vars"]["ansible_ssh_args"] ].each { expect(_1).to include("ControlMaster=auto", "ControlPersist=60s", "IdentitiesOnly=yes") }
    [ second["ssh"], second["vars"]["ansible_ssh_args"] ].each { expect(_1).to include("ControlMaster=no", "ControlPath=none", "IdentityAgent=none", "IdentitiesOnly=yes").and(satisfy { |args| args.exclude?("ControlPersist") }) }
    expect(web.reload.ssh_keys.map { _1.values_at("name", "kind") }).to eq([ %w[Console console], %w[laptop personal], %w[shop deploy], [ "by hand", "personal" ] ])
    expect([ web.ssh_keys_note, web.ssh_keys_read_at.present?, key.reload.used_at.present?, key.missing ]).to eq([ nil, true, true, [] ])
    expect(run!.summary).to eq("Every instance had the deploy key already.")
    expect(plays.size).to eq(2)
  end

  it "signs in once where the keys were there already" do
    instance!("web-1")
    answer("web-1", "put", { changed: false, token: nil, keys: listed("#{public_key(:second)} x") })
    expect(run!.state).to eq("succeeded")
    expect(plays.size).to eq(1)
  end

  it "puts a report of many keys together, and believes none that has a part missing" do
    web = instance!("web-1")
    first = { changed: false, token: nil, part: 1, parts: 2, keys: listed(laptop) }
    answer("web-1", "put", [ first, first.merge(part: 2, keys: listed("#{public_key(:second)} x")) ])
    expect(run!.state).to eq("succeeded")
    expect(web.reload.ssh_keys.map { _1["name"] }).to eq(%w[laptop shop])
    web.update!(ssh_keys: nil)
    answer("web-1", "put", [ first ])
    expect(run!.state).to eq("failed")
    expect(web.reload.ssh_keys_note).to eq("The play's report isn't the shape ssh_keys.yml prints")
  end

  it "puts a key that changed meanwhile on no more instances" do
    db, web = instance!("db-1"), instance!("web-1")
    %w[db-1 web-1].each { good(_1) }
    allow_any_instance_of(described_class).to receive(:put).and_wrap_original do |put, *given|
      put.call(*given).tap { key.update!(everywhere_at: 1.minute.from_now) }
    end
    expect(lines(run!).last).to include("shop's deploy key was changed while it was being added: it went on no more instances")
    expect([ db, web ].map { _1.reload.ssh_keys.present? }).to eq([ true, false ])
  end

  describe "a key for every instance" do
    let(:added) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "n" * 32 ].pack("Na*Na*") ].pack('m0')}" }
    let!(:own) { SshKey.create!(kind: "personal", name: "laptop-2", public_key: added, fingerprint: Integrations::InstanceAccess.fingerprint(added), main_at: Time.current, everywhere_at: Time.current) }

    before do
      SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
      fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{added} laptop-2\",\n]\n")
    end

    it "goes on without a deploy key too, and with one where both are approved" do
      key.update!(everywhere_at: nil)
      web = instance!("web-1")
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{added} x") })
      expect(run!.summary).to eq("Laptop-2 is on web-1 now.")
      expect(JSON.parse(plays.sole[4])["ssh_keys_wanted"]).to eq([ laptop, "#{added} laptop-2", "#{public_key} homelab-console-worker" ])
      key.update!(everywhere_at: Time.current)
      web.update!(ssh_keys: nil)
      expect(run!.state).to eq("failed")
      expect(web.reload.ssh_keys_note).to eq("web-1 doesn't report the deploy key it was given")
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{added} x", "#{public_key(:second)} y") })
      expect(run!.summary).to eq("The deploy key and laptop-2 are on web-1 now.")
      expect(run!.summary).to eq("Every instance had the deploy key and laptop-2 already.")
    end

    it "starts for each tenant with an instance that is on and hasn't got it" do
      new_tenant!("payments")
      instance!("web-1")
      instance!("off-1", power_state: "off")
      Instance.create!(tenant: "payments", name: "pay-1", address: "module.pay-1", in_git: true, in_state: true, power_state: "on")
      Runs.put_owed_keys!(own)
      expect(Run.where(job_type: "ssh_keys").pluck(:root)).to match_array(%w[payments shop])
      expect(Runs.put_owed_keys!(own)).to be_nil
    end

    it "touches nothing while main lists a key that nobody added here, and takes the owner's word for it" do
      instance!("web-1")
      fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{public_key} worker\",\n  \"#{added} who\",\n]\n")
      own.update!(stranger: true)
      expect(lines(run!).last).to include("main lists a key that nobody added in this console (who): look at it in Settings, SSH keys. Nothing was changed")
      expect(plays).to be_empty
      own.known!(actor: operator)
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{added} x", "#{public_key(:second)} y") })
      expect(run!.state).to eq("succeeded")
    end
  end

  it "goes on past one it can't get into and one that is off, says why of each, and tries them again when that may help" do
    db, web, old = instance!("db-1"), instance!("web-1"), instance!("old-1", power_state: "off")
    good("web-1")
    answer("db-1", "put", nil, recap: "ok=0 changed=0 unreachable=1 failed=0", error: "fatal: [db-1.example.net]: UNREACHABLE! => {\"msg\": \"Connection timed out\"}\n")
    run = run!
    reach = "Can't reach db-1: check that it's on and that its address is right"
    expect(run).to have_attributes(state: "failed", summary: "The deploy key is on web-1 now. old-1 is off: it goes on once it's back. It isn't on db-1: #{reach}.")
    expect([ db, web, old ].map { _1.reload.ssh_keys_note }).to eq([ reach, nil, "It's off" ])
    expect(Runs.put_owed_keys!(key).parameters).to eq("tenant" => "shop")
    expect(Runs.put_owed_keys!(key)).to be_nil # one is at it
    Run.where(state: "queued").delete_all
    OwedSshKeysJob.perform_now
    expect(Run.where(job_type: "ssh_keys", state: "queued").count).to eq(1)
    Run.where(state: "queued").delete_all
    db.update!(power_state: "off")
    expect(Runs.put_owed_keys!(key)).to be_nil
    db.update!(power_state: "on")
    key.update!(everywhere_at: nil)
    expect(Runs.put_owed_keys!(key)).to be_nil
    Integration.for("vm_access").destroy!
    OwedSshKeysJob.perform_now
    expect(Run.where(state: "queued")).to be_empty
  end

  it "says that the instance puts its old keys back when the console can't sign in anew" do
    web = instance!("web-1")
    good("web-1")
    answer("web-1", "keep", nil, recap: "ok=0 changed=0 unreachable=1 failed=0", error: "fatal: [web-1.example.net]: UNREACHABLE! => {\"msg\": \"Permission denied (publickey)\"}\n")
    expect(run!.state).to eq("failed")
    expect(web.reload).to have_attributes(ssh_keys: nil, ssh_keys_note: "The console couldn't sign in to web-1 again, so it puts its old keys back by itself within 2 minutes")
  end

  it "believes no report that isn't the play's, nor one without the key" do
    web = instance!("web-1")
    shape = "The play's report isn't the shape ssh_keys.yml prints"
    undone = "The console couldn't sign in to web-1 again, so it puts its old keys back by itself within 2 minutes"
    { { changed: true, token: "x; reboot", keys: [] } => undone, { changed: false } => shape, "{" => shape, nil => shape,
      { changed: false, keys: listed(laptop) } => "web-1 doesn't report the deploy key it was given" }.each do |said, why|
      answer("web-1", "put", said)
      expect(run!.state).to eq("failed")
      expect(web.reload).to have_attributes(ssh_keys: nil, ssh_keys_note: why)
    end
    expect(plays.size).to eq(5) # what isn't a token is never handed on
    answer("web-1", "put", nil, recap: "ok=2 changed=0 unreachable=0 failed=1")
    run!
    expect(web.reload.ssh_keys_note).to eq("The keys weren't added to web-1: read the log")
  end

  it "touches nothing for a key that isn't approved for them, or isn't the one on main" do
    instance!("web-1")
    on_main(Generated::DeployKeyFile.new(tenant: "shop", public_key:).content)
    expect(lines(run!).last).to include("main has another deploy key for shop than the one approved here: nothing was changed")
    fake.join("shop.tfvars").delete
    expect(lines(run!).last).to include("main has no deploy key for shop: nothing was changed")
    key.update!(everywhere_at: nil)
    expect(lines(run!).last).to include("shop's deploy key isn't approved for its instances: nothing was changed")
    key.update!(everywhere_at: Time.current)
    on_main(Generated::DeployKeyFile.new(tenant: "shop", public_key: public_key(:second)).content)
    allow(Integrations::Checks::VmAccess).to receive(:public_key).and_return(nil)
    expect(lines(run!).last).to include("the Instance access key can't be read")
    expect(plays).to be_empty
  end

  describe Runs::SshKeysReadJob do
    def read!
      run = Runs.read_ssh_keys!(tenant: "shop", actor: operator)
      described_class.perform_now(run.id)
      run.reload
    end

    it "reads which keys open each instance, changes nothing, and keeps what it knew of one it can't read" do
      web, db = instance!("web-1"), instance!("db-1", ssh_keys: [ { "name" => "laptop", "fingerprint" => "SHA256:x", "kind" => "personal" } ])
      old = instance!("old-1", power_state: "off")
      instance!("gone-1", in_state: false)
      answer("web-1", "read", { changed: false, token: nil, keys: listed(laptop, "#{public_key} an old comment", "#{public_key(:second)} x") })
      answer("db-1", "read", nil, recap: "ok=1 changed=0 unreachable=0 failed=1")
      expect(read!).to have_attributes(state: "succeeded", summary: "Read the keys of web-1. Couldn't read those of old-1 and db-1.")
      expect(plays.map { JSON.parse(_1[4]) }).to all(eq("ssh_keys_user" => "engineer", "ssh_keys_only_read" => true))
      expect(web.reload.ssh_keys.map { _1.values_at("name", "kind") }).to eq([ %w[laptop personal], %w[Console console], %w[shop deploy] ])
      expect([ web.ssh_keys_read_at.present?, web.ssh_keys_unread, key.reload.used_at.present? ]).to eq([ true, nil, true ])
      expect(db.reload).to have_attributes(ssh_keys: [ include("fingerprint" => "SHA256:x") ], ssh_keys_read_at: nil, ssh_keys_unread: "Its keys can't be read: the run's log says why")
      expect(old.reload.ssh_keys_unread).to eq("It's off")
    end

    it "takes a key that main hasn't got for no approved one, and fails when it could read none" do
      web = instance!("web-1")
      key.update!(main_at: nil)
      answer("web-1", "read", { changed: false, token: nil, keys: listed("#{public_key(:second)} x") })
      expect(read!.state).to eq("succeeded")
      expect(key.reload.used_at).to be_nil
      answer("web-1", "read", nil, recap: "ok=0 changed=0 unreachable=1 failed=0", error: "fatal: [web-1.example.net]: UNREACHABLE! => {\"msg\": \"Connection timed out\"}\n")
      expect(read!).to have_attributes(state: "failed", summary: "Couldn't read those of web-1.")
      expect(web.reload.ssh_keys.size).to eq(1)
      web.update!(removed_at: Time.current)
      expect(read!).to have_attributes(state: "succeeded", summary: "The tenant has no instances.")
    end

    it "takes its turn with the run that adds keys, by tenant, and says which keys options limit" do
      adds, reads = Runs.put_keys!(tenant: "shop", actor: operator), Runs.read_ssh_keys!(tenant: "shop", actor: operator)
      expect(described_class.new(reads.id).concurrency_key).to eq(Runs::SshKeysJob.new(adds.id).concurrency_key)
      web = instance!("web-1")
      answer("web-1", "read", { changed: false, token: nil, keys: [ *listed(laptop).map { _1.merge(limited: true) }, *listed("#{public_key} x").map { _1.merge(limited: false) } ] })
      described_class.perform_now(reads.id)
      expect(web.reload.ssh_keys.map { _1["limited"] }).to eq([ true, nil ])
    end

    it "marks a key that main says was removed, but not one that belongs there" do
      web = instance!("web-1")
      answer("web-1", "read", { changed: false, token: nil, keys: listed(laptop, "#{public_key(:second)} x") })
      gone = [ laptop, public_key(:second) ].map { { "fingerprint" => Integrations::InstanceAccess.fingerprint(_1), "name" => "x", "tenant" => nil, "on" => "2026-12-01" } }
      fake.join("ssh_keys_removed.yml").write(Generated::RemovedKeysFile.new(keys: gone).content)
      read!
      expect(web.reload.ssh_keys.map { _1["removed"] }).to eq([ true, nil ])
      fake.join("ssh_keys_removed.yml").write("removed: []\n")
      run = read!
      expect([ run.state, web.reload.ssh_keys.map { _1["removed"] } ]).to eq([ "succeeded", [ nil, nil ] ])
      expect(lines(run)).to include(/ssh_keys_removed.yml isn't as the console wrote it/)
    end

    it "runs daily for each tenant with an instance that wasn't stopped, once at a time" do
      instance!("web-1")
      SshKeysReadsJob.perform_now
      SshKeysReadsJob.perform_now
      run = Run.where(job_type: "ssh_keys_read").sole
      expect([ run.root, RunTitle.new(run).to_s, Run.listed.exists?(run.id) ]).to eq([ "shop", "Read the SSH keys on shop's instances", false ])
      run.destroy!
      Instance.update_all(power_state: "off", stopped_at: Time.current)
      SshKeysReadsJob.perform_now
      Integration.for("vm_access").destroy!
      Instance.update_all(power_state: "on", stopped_at: nil)
      SshKeysReadsJob.perform_now
      expect(Run.where(job_type: "ssh_keys_read")).to be_empty
    end
  end

  describe Runs::SshKeysRemoveJob do
    let(:kept) { SshKey.create!(kind: "deploy", tenant: "payments", name: "payments", public_key: other, fingerprint: Integrations::InstanceAccess.fingerprint(other), main_at: Time.current) }
    let(:other) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "p" * 32 ].pack("Na*Na*") ].pack('m0')}" }
    let!(:web) { moved!("web-1") }

    before { new_tenant!("payments") }

    def moved!(name, **) = instance!(name, ssh_keys: [ { "name" => "payments", "fingerprint" => kept.fingerprint, "kind" => "deploy" } ], **)

    def ask! = SshKeyRemoval.ask!(key: kept, actor: operator, seen: kept.elsewhere_as)

    def remove!
      run = Run.where(job_type: "ssh_keys_remove", state: "queued").last || Runs.take_keys_off!(tenant: "shop", actor: operator)
      described_class.perform_now(run.id)
      run.reload
    end

    it "takes it off with the console's own key kept, by a connection of its own, and is done once the instance reports it gone" do
      ask!
      answer("web-1", "put", { changed: true, token:, keys: [] })
      answer("web-1", "keep", { changed: true, token:, keys: listed("#{public_key} x", laptop) })
      expect(remove!).to have_attributes(state: "succeeded", summary: "Removed payments from web-1.")
      expect(plays.map { JSON.parse(_1[4]) }).to eq([ { "ssh_keys_user" => "engineer", "ssh_keys_wanted" => [ "#{public_key} homelab-console-worker" ], "ssh_keys_removed" => [ kept.fingerprint ] }, { "ssh_keys_keep" => token } ])
      expect(web.reload.ssh_keys.map { _1["name"] }).to eq(%w[Console laptop])
      expect([ SshKeyRemoval.sole.done_at.present?, kept.elsewhere, remove!.summary ]).to eq([ true, [], "No key was left to remove." ])
    end

    it "keeps asking of one that is off or can't be done, says why, and tries again daily and once it is on" do
      moved!("old-1", power_state: "off")
      ask!
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{other} x") })
      expect(remove!).to have_attributes(state: "failed", summary: "old-1 is off: payments goes once it's back. web-1 still reports payments.")
      expect(SshKeyRemoval.pending.map(&:note)).to contain_exactly("It's off", "web-1 still reports payments")
      expect(web.reload.ssh_keys.size).to eq(1)
      OwedSshKeysJob.perform_now
      OwedSshKeysJob.perform_now
      expect(Run.where(job_type: "ssh_keys_remove", state: "queued").sole).to have_attributes(root: "shop", started_by_type: "system")
      web.update!(power_state: "off")
      expect(SshKeyRemoval.owed_tenants).to eq([])
    end

    it "says why it never got to them, so the key leaves main all the same" do
      ask!
      allow_any_instance_of(described_class).to receive(:console_public_key).and_raise(Runs::Failure.new("refused", "the key can't be read."))
      allow(SshKey).to receive(:finish_removals!)
      expect(remove!.state).to eq("failed")
      expect(SshKeyRemoval.pending.sole.note).to eq("the key can't be read")
      expect(SshKey).to have_received(:finish_removals!)
    end

    it "leaves one that moved since to a run in its tenant" do
      db = moved!("db-1")
      ask!
      %w[db-1 web-1].each { answer(_1, "put", { changed: false, token: nil, keys: listed("#{public_key} x") }) }
      allow_any_instance_of(described_class).to receive(:take_off).and_wrap_original do |take, instance, *given|
        take.call(instance, *given).tap { web.update!(tenant: "payments") if instance == db }
      end
      expect(remove!).to have_attributes(state: "succeeded", summary: "db-1 hasn't got payments. web-1 has moved to payments: a run there goes on.")
      expect([ plays.map { _1[2] }, SshKeyRemoval.pending.sole.instance ]).to eq([ [ "db-1.example.net" ], web ])
      expect(Run.where(job_type: "ssh_keys_remove", state: "queued").sole.root).to eq("payments")
    end

    it "never takes off a key that belongs there by now, nor the console's" do
      ask!
      SshKeyRemoval.create!(instance: web, fingerprint: console_key, key_name: "Console", asked_by_label: "x")
      SshKeyRemoval.create!(instance: web, fingerprint: Integrations::InstanceAccess.fingerprint(laptop), key_name: "laptop", asked_by_label: "x")
      on_main(Generated::DeployKeyFile.new(tenant: "shop", public_key: other).content)
      expect(remove!.summary).to eq("No key was left to remove.")
      expect([ SshKeyRemoval.count, plays ]).to eq([ 0, [] ])
    end
  end
end
