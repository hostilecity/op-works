require "rails_helper"

# An instance's own deploy key on one that exists (DEPLOY-KEY-INSTANCE), against stand-ins for git, ansible-inventory and ansible-playbook.
# What the script does on an instance is ansible/tests/test_ssh_keys.py's, and real_ssh_keys.py's with OpenSSH and systemd.
RSpec.describe Runs::SshKeysJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:laptop) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "a" * 32 ].pack("Na*Na*") ].pack('m0')} laptop" }
  let(:token) { "0123456789abcdef" * 2 }
  let(:key) { { "public_key" => public_key(:second), "fingerprint" => console_key(:second), "by" => "jane@example.com", "main_at" => "2026-12-28T09:00:00Z" } }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def plays = calls.select { _1["tool"] == "ansible-playbook" }.map { _1["args"] }

  def lines(run) = run.log_lines.pluck(:text)

  def instance!(name, **) = Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", deploy_key: key, **)

  def listed(*keys) = keys.map { |line| { fingerprint: Integrations::InstanceAccess.fingerprint(line), comment: line.split(" ", 3)[2].to_s } }

  # What a step's play prints for a host. said: its report, the parts of one, or nil for none.
  def answer(host, step, said, recap: "ok=6 changed=1 unreachable=0 failed=0", error: nil)
    parts = said.is_a?(Array) ? said : [ said.is_a?(Hash) ? { part: 1, parts: 1, **said } : said ].compact
    message = parts.map { |part| "ok: [#{host}.example.net] => (item=a part of the report) => {\n    \"msg\": #{"OP_WORKS_SSH_KEYS #{part.is_a?(String) ? part : part.to_json}".to_json}\n}\n" }.join
    fake.join("play_#{host}.example.net_#{step}").write("#{message}#{error}PLAY RECAP ****\n#{host}.example.net : #{recap}\n")
  end

  def good(host)
    keys = listed("#{public_key} homelab-console-worker", laptop, "#{public_key(:second)} web-1-deploy-key", "#{laptop.sub('YWFh', 'YmJi').split.first(2).join(' ')} by hand")
    answer(host, "put", { changed: true, token:, keys: })
    answer(host, "keep", { changed: true, token:, keys: })
  end

  def on_main(text, name = "web-1") = fake.join("instance_#{name}.deploy.pub").write(text)

  def helper_status(instance) = ApplicationController.helpers.instance_key_status(instance)

  def run!(**)
    run = Runs.put_keys!(tenant: "shop", actor: operator, **)
    described_class.perform_now(run.id)
    run.reload
  end

  before do
    new_tenant!("shop", root_written: true)
    infrastructure_app!("example/infra", actor: operator)
    vm_access!
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => %w[web-1 db-1].to_h { [ "#{_1}.example.net", { "instance_tenant" => "shop", "instance_name" => _1 } ] } } }.to_json)
    fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n]\n")
    %w[web-1 db-1 old-1].each { on_main("#{public_key(:second)} #{_1}-deploy-key\n", _1) }
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], ssh: ENV["ANSIBLE_SSH_ARGS"], vars: ARGV.last.start_with?("@") ? JSON.parse(File.read(ARGV.last[1..])) : nil }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => <<~PLAY }.each do |tool, body|
      case "$1" in
        clone)
          mkdir -p "$8/ansible" "$8/tf-config/tenants/shop" "$8/tf-config/generated/ssh_keys"
          cp "#{fake}/shared.tfvars" "$8/tf-config/"
          cp "#{fake}"/instance_*.deploy.* "$8/tf-config/tenants/shop/" 2>/dev/null
          [ -f "#{fake}/ssh_keys_removed.yml" ] && cp "#{fake}/ssh_keys_removed.yml" "$8/tf-config/generated/"
          for list in shop old; do [ -f "#{fake}/$list.tfvars" ] && cp "#{fake}/$list.tfvars" "$8/tf-config/generated/ssh_keys/"; done ;;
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

  it "adds what main lists, the console's own and the instance's, then keeps it by a connection of its own, and records what opens it" do
    web = instance!("web-1", ssh_keys_note: "Can't reach web-1")
    good("web-1")
    run = run!
    expect(run).to have_attributes(state: "succeeded", summary: "The deploy key is on web-1 now."), lines(run).last
    put, keep = plays
    expect(put.first(3)).to eq([ "ssh_keys.yml", "--limit", "web-1.example.net" ])
    expect(JSON.parse(put[4])).to eq("ssh_keys_user" => "engineer", "ssh_keys_wanted" => [ laptop, "#{public_key} homelab-console-worker", "#{public_key(:second)} web-1-deploy-key" ], "ssh_keys_removed" => [])
    expect(JSON.parse(keep[4])).to eq("ssh_keys_keep" => token)
    first, second = calls.select { _1["tool"] == "ansible-playbook" }
    [ first["ssh"], first["vars"]["ansible_ssh_args"] ].each { expect(_1).to include("ControlMaster=auto", "ControlPersist=60s", "IdentitiesOnly=yes") }
    [ second["ssh"], second["vars"]["ansible_ssh_args"] ].each { expect(_1).to include("ControlMaster=no", "ControlPath=none", "IdentityAgent=none", "IdentitiesOnly=yes").and(satisfy { |args| args.exclude?("ControlPersist") }) }
    expect(web.reload.ssh_keys.map { _1.values_at("name", "kind") }).to eq([ %w[Console console], %w[laptop personal], [ "its deploy key", "deploy" ], [ "by hand", "personal" ] ])
    expect([ web.ssh_keys_note, web.ssh_keys_read_at.present?, InstanceKey.owed("shop") ]).to eq([ nil, true, [] ])
    expect(run!.summary).to eq("Every instance had the deploy key already.")
    expect(plays.size).to eq(2)
  end

  it "puts no key back that the console had before, though main lists it" do
    instance!("web-1")
    good("web-1")
    SshKey.transaction { SshKey.taken!([ Integrations::InstanceAccess.fingerprint(laptop) ]) }
    SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
    earlier = "#{laptop.sub('YWFh', 'YmJi').split.first(2).join(' ')} homelab-console-worker"
    fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{earlier}\",\n]\n")
    SshKey.transaction { SshKey.console_seen!(Integrations::InstanceAccess.fingerprint(earlier)) }
    expect(run!.state).to eq("succeeded")
    expect(JSON.parse(plays.first[4])["ssh_keys_wanted"]).to eq([ laptop, "#{public_key} homelab-console-worker", "#{public_key(:second)} web-1-deploy-key" ])
  end

  describe "for a key that was replaced" do
    let(:old) { console_key(:third) }
    let!(:web) { instance!("web-1", old_deploy_keys: [ old ], ssh_keys: [ { "fingerprint" => old, "kind" => "deploy" } ]) }

    def off!(*fingerprints) = fake.join("instance_web-1.deploy.old").write(Generated::OldKeysFile.new(tenant: "shop", name: "web-1", keys: fingerprints.map { { "fingerprint" => _1, "on" => "2026-12-28" } }).content)

    it "takes the old one off in the same write, and never one that belongs there" do
      off!(old, console_key)
      good("web-1")
      expect(run!).to have_attributes(state: "succeeded", summary: "The deploy key is on web-1 now.")
      expect(JSON.parse(plays.first[4])["ssh_keys_removed"]).to eq([ old ])
      expect([ web.reload.opened_by?(old), web.deploy_key_owed? ]).to eq([ false, false ])
    end

    it "goes on though the new one is there, until the old one is off, and says so when it isn't" do
      web.update!(ssh_keys: [ { "fingerprint" => old }, { "fingerprint" => console_key(:second) } ])
      expect(InstanceKey.owed("shop")).to eq([ web ])
      off!(old)
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{public_key(:second)} x", "#{public_key(:third)} y") })
      expect(run!.state).to eq("failed")
      expect(web.reload).to have_attributes(ssh_keys_note: "web-1 still reports the deploy key that was taken off", deploy_key_owed?: true)
    end

    it "takes one that was removed off, and gives the instance none, while main has none" do
      web.update!(deploy_key: nil)
      off!(old)
      expect(run!.state).to eq("failed")
      expect(web.reload.ssh_keys_note).to eq("main has a deploy key for web-1")
      fake.join("instance_web-1.deploy.pub").delete
      answer("web-1", "put", { changed: true, token:, keys: listed(laptop) })
      answer("web-1", "keep", { changed: true, token:, keys: listed(laptop) })
      expect(run!).to have_attributes(state: "succeeded", summary: "The deploy key is off web-1 now.")
      asked = JSON.parse(plays.first[4])
      expect([ asked["ssh_keys_removed"], asked["ssh_keys_wanted"].size ]).to eq([ [ old ], 2 ])
      expect(web.reload.deploy_key_owed?).to be(false)
      web.update!(ssh_keys: nil) # nobody knows what it has
      OwedSshKeysJob.perform_now
      expect(Run.where(job_type: "ssh_keys", state: "queued").count).to eq(1)
    end

    it "does nothing while the list of old ones isn't as the console wrote it" do
      fake.join("instance_web-1.deploy.old").write("#{console_key}\n")
      expect(run!.state).to eq("failed")
      expect([ web.reload.ssh_keys_note, fake.join("calls").read.include?("ansible-playbook") ]).to match([ /instance_web-1.deploy.old isn't as the console wrote it/, false ])
    end
  end

  describe "for the console's new key" do
    let(:old) { console_key }
    let(:new) { console_key(:third) }
    let(:both) { [ laptop, "#{public_key} homelab-console-worker", "#{public_key(:third)} homelab-console-worker" ] }
    let!(:rotation) { ConsoleKeyRotation.create!(state: "putting", old_public_key: public_key, old_fingerprint: old, new_public_key: public_key(:third), new_fingerprint: new) }
    let!(:web) { instance!("web-1", deploy_key: nil, console_key: old, ssh_keys: [ { "fingerprint" => old } ]) }

    before do
      fake.join("instance_web-1.deploy.pub").delete
      fake.join("shared.tfvars").write("admin_ssh_public_keys = #{both.to_json}\n")
    end

    it "puts it beside the old one, keeps that, and has the rotation go on" do
      %w[put keep].each { answer("web-1", _1, { changed: true, token:, keys: listed(*both) }) }
      expect(run!).to have_attributes(state: "succeeded", summary: "The console's new key is on web-1 now.")
      asked = JSON.parse(plays.first[4])
      expect([ asked["ssh_keys_wanted"], asked["ssh_keys_removed"] ]).to eq([ both, [] ])
      expect([ web.reload.opened_by?(new), web.opened_by?(old), ConsoleKeyRotationJob ]).to match([ true, true, have_been_enqueued ])
    end

    it "says so when it isn't there after all" do
      answer("web-1", "put", { changed: false, token: nil, keys: listed(*both.first(2)) })
      expect(run!.state).to eq("failed")
      expect(web.reload.ssh_keys_note).to eq("web-1 doesn't report the console's new key it was given")
    end

    it "takes the old one off once the new one is the console's, though main still lists it, and never the one it signs in with" do
      vm_access_was = Integration.for("vm_access")
      rotation.update!(state: "stopped")
      vm_access!(:third)
      rotation.update!(state: "clearing")
      expect(vm_access_was.reload.credential).to eq(VmAccessSupport.pair(:third).first)
      web.update!(ssh_keys: [ { "fingerprint" => old }, { "fingerprint" => new } ])
      %w[put keep].each { answer("web-1", _1, { changed: true, token:, keys: listed(both.first, both.last) }) }
      expect(run!).to have_attributes(state: "succeeded", summary: "What was removed is off web-1 now.")
      asked = JSON.parse(plays.first[4])
      expect([ asked["ssh_keys_wanted"], asked["ssh_keys_removed"] ]).to eq([ [ both.first, both.last ], [ old ] ])
      expect(web.reload.opened_by?(old)).to be(false)
    end
  end

  describe "for a key that was taken off every instance" do
    let(:old) { console_key(:third) }
    let!(:web) { instance!("web-1", ssh_keys: [ { "fingerprint" => console_key(:second) }, { "fingerprint" => old } ]) }

    def removed_on_main(*keys) = fake.join("ssh_keys_removed.yml").write(Generated::RemovedKeysFile.new(keys: keys.map { { "fingerprint" => _1, "name" => "old laptop", "on" => "2026-12-28" } }).content)

    it "takes it off as main's list has it, and never one that belongs there" do
      removed_on_main(old, console_key)
      RemovedSshKey.create!(fingerprint: old, name: "old laptop", removed_on: "2026-12-28")
      good("web-1")
      expect(run!).to have_attributes(state: "succeeded", summary: "What was removed is off web-1 now.")
      expect(JSON.parse(plays.first[4])["ssh_keys_removed"]).to eq([ old ])
      expect(SshKey.owed("shop")).to eq([])
    end

    it "leaves the instance's own deploy key, whatever else was taken off" do
      web.update!(old_deploy_keys: [ console_key(:first) ], ssh_keys: [ { "fingerprint" => console_key(:second) }, { "fingerprint" => old } ])
      removed_on_main(old, console_key(:second))
      [ old, console_key(:second) ].each { RemovedSshKey.create!(fingerprint: _1, name: "old", removed_on: "2026-12-28") }
      good("web-1")
      2.times { run! }
      expect([ plays.size, JSON.parse(plays.first[4])["ssh_keys_removed"], web.reload.opened_by?(console_key(:second)) ]).to eq([ 2, [ old ], true ])
    end

    it "gives no instance one whose removal didn't go through, though main lists it, until it is put back" do
      line = "#{public_key(:third)} laptop-2"
      row = SshKey.create!(kind: "personal", name: "laptop-2", public_key: public_key(:third), fingerprint: old, removing: { "change" => 1, "started" => true })
      SshKey.kept!(instance_double(ChangeRequest, id: 1))
      fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{line}\",\n]\n")
      SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
      web.update!(ssh_keys: [])
      good("web-1")
      expect(run!.state).to eq("succeeded")
      expect(JSON.parse(plays.first[4])["ssh_keys_wanted"]).not_to include(line)
      expect(SshKey.without_earlier([ line ])).to eq([]) # nor a new one
      row.reload.known!(actor: operator)
      expect(SshKey.without_earlier([ line ])).to eq([ line ])
    end

    it "puts a new one in an old one's place in one write, with one undo" do
      SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop), everywhere_at: Time.current)
      RemovedSshKey.create!(fingerprint: old, name: "laptop", removed_on: "2026-12-28")
      removed_on_main(old)
      good("web-1")
      expect(run!).to have_attributes(state: "succeeded", summary: "laptop is on web-1 now. What was removed is off web-1 now.")
      asked = JSON.parse(plays.first[4])
      expect([ plays.size, asked["ssh_keys_wanted"].include?(laptop), asked["ssh_keys_removed"] ]).to eq([ 2, true, [ old ] ])
    end

    it "takes one off whose removal is under way, before main has it, and says so when it is still there" do
      SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
      row = SshKey.create!(kind: "personal", name: "laptop-2", public_key: public_key(:third), fingerprint: old, removing: { "change" => 1, "started" => true }, everywhere_at: Time.current)
      fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{public_key(:third)} laptop-2\",\n]\n")
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{public_key(:second)} x", "#{public_key(:third)} y") })
      expect(run!.state).to eq("failed")
      asked = JSON.parse(plays.first[4])
      expect([ asked["ssh_keys_removed"], asked["ssh_keys_wanted"].join.include?(row.public_key) ]).to eq([ [ old ], false ])
      expect(web.reload.ssh_keys_note).to eq("web-1 still reports laptop-2 that was taken off")
    end

    it "changes nothing while main's list of them isn't as the console wrote it" do
      RemovedSshKey.create!(fingerprint: old, name: "old laptop", removed_on: "2026-12-28")
      fake.join("ssh_keys_removed.yml").write("removed: []\n")
      expect(run!).to have_attributes(state: "failed")
      expect(fake.join("calls").read).not_to include("ansible-playbook")
    end
  end

  it "says on each instance that waits what holds the whole run up, until that is put right" do
    old = console_key(:third)
    web = instance!("web-1", deploy_key: nil, old_deploy_keys: [ old ], ssh_keys: [ { "fingerprint" => old, "kind" => "deploy" } ])
    db = instance!("db-1")
    had = instance!("had-1", ssh_keys: [ { "fingerprint" => console_key(:second), "kind" => "deploy" } ])
    SshKey.transaction { SshKey.taken!([ Integrations::InstanceAccess.fingerprint(laptop) ]) }
    SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
    list = ->(*lines) { fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n#{lines.map { "  \"#{_1}\",\n" }.join}]\n") }
    notes = -> { [ web, db, had ].map { _1.reload.ssh_keys_note } }
    list.(laptop, "#{public_key(:third)} who")
    expect(run!.state).to eq("failed")
    why = "Main lists a key that nobody added in this console (who): look at it in Settings, SSH keys"
    expect(notes.call).to eq([ why, why, nil ])
    expect(helper_status(web)).to eq([ :warn, "Not off web-1 yet", "#{why}. It still works" ])
    list.()
    expect(run!.state).to eq("failed")
    expect(notes.call).to eq([ *[ "tf-config/generated/ssh_keys.tfvars is missing, so nobody knows which keys belong on the instances. Put it back as it was in a pull request" ] * 2, nil ])
    list.(laptop)
    on_main("#{public_key(:second)} x\n", "db-1")
    good("db-1")
    run!
    expect(db.reload.ssh_keys_note).to be_nil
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
    expect(web.reload.ssh_keys.map { _1["name"] }).to eq([ "laptop", "its deploy key" ])
    web.update!(ssh_keys: nil)
    answer("web-1", "put", [ first ])
    expect(run!.state).to eq("failed")
    expect(web.reload.ssh_keys_note).to eq("The play's report isn't the shape ssh_keys.yml prints")
  end

  it "puts each instance's own key on it, and one that changed meanwhile on none" do
    db, web = instance!("db-1", deploy_key: key.merge("public_key" => public_key(:third), "fingerprint" => console_key(:third))), instance!("web-1")
    on_main("#{public_key(:third)} db-1-deploy-key\n", "db-1")
    answer("db-1", "put", { changed: false, token: nil, keys: listed("#{public_key(:third)} x") })
    allow_any_instance_of(described_class).to receive(:put).and_wrap_original do |put, *given|
      put.call(*given).tap { web.update!(deploy_key: key.merge("fingerprint" => console_key)) }
    end
    expect(run!.state).to eq("failed")
    expect(JSON.parse(plays.sole[4])["ssh_keys_wanted"].last).to eq("#{public_key(:third)} db-1-deploy-key")
    expect(db.reload.opened_by?(console_key(:third))).to be(true)
    expect(web.reload).to have_attributes(ssh_keys: nil, ssh_keys_note: "web-1's deploy key was changed while the run was under way")
  end

  describe "a key for every instance" do
    let(:added) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "n" * 32 ].pack("Na*Na*") ].pack('m0')}" }
    let!(:own) { SshKey.create!(kind: "personal", name: "laptop-2", public_key: added, fingerprint: Integrations::InstanceAccess.fingerprint(added), main_at: Time.current, everywhere_at: Time.current) }

    before do
      SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
      fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{added} laptop-2\",\n]\n")
    end

    it "goes on without a deploy key too, and with one where both are approved" do
      web = instance!("web-1", deploy_key: nil)
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{added} x") })
      expect(run!.summary).to eq("laptop-2 is on web-1 now.")
      expect(JSON.parse(plays.sole[4])["ssh_keys_wanted"]).to eq([ laptop, "#{added} laptop-2", "#{public_key} homelab-console-worker" ])
      web.reload.update!(ssh_keys: nil, deploy_key: key)
      expect(run!.state).to eq("failed")
      expect(web.reload.ssh_keys_note).to eq("web-1 doesn't report the deploy key it was given")
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{public_key(:second)} y") })
      expect(run!.state).to eq("failed")
      expect(web.reload.ssh_keys_note).to eq("web-1 doesn't report laptop-2 it was given")
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{added} x", "#{public_key(:second)} y") })
      expect(run!.summary).to eq("laptop-2 and the deploy key are on web-1 now.")
      expect(run!.summary).to eq("Every instance had laptop-2 and the deploy key already.")
    end

    it "goes on past a deploy key that isn't the one on main or that nobody made here, and says what each instance waited for" do
      web, db = instance!("web-1", deploy_key: key.merge("stranger" => true)), instance!("db-1")
      on_main("#{public_key(:second)} x\n", "db-1")
      %w[web-1 db-1].each { |name| answer(name, "put", { changed: false, token: nil, keys: listed("#{added} x", "#{public_key(:second)} y") }) }
      expect(run!.summary).to eq("laptop-2 and the deploy key are on db-1 now. laptop-2 is on web-1 now.")
      expect(plays.map { JSON.parse(_1[4])["ssh_keys_wanted"].size }).to eq([ 4, 3 ])
      expect([ web, db ].map { _1.reload.ssh_keys_note }).to eq([ nil, nil ])
    end

    it "goes on where a deploy key comes off too, and leaves the list of old ones alone where nothing is owed of it" do
      gone, had = console_key(:third), { "fingerprint" => console_key(:second) }
      web = instance!("web-1", deploy_key: nil, old_deploy_keys: [ gone ], ssh_keys: [ { "fingerprint" => gone, "kind" => "deploy" } ])
      instance!("db-1", deploy_key: key.merge("fingerprint" => console_key(:second)), old_deploy_keys: [ gone ], ssh_keys: [ had ])
      fake.join("instance_web-1.deploy.pub").delete
      %w[web-1 db-1].each { |name| fake.join("instance_#{name}.deploy.old").write(Generated::OldKeysFile.new(tenant: "shop", name:, keys: [ { "fingerprint" => gone, "on" => "2026-12-28" } ]).content) }
      answer("web-1", "put", { changed: false, token: nil, keys: listed("#{added} x") })
      answer("db-1", "put", { changed: false, token: nil, keys: listed("#{added} x", "#{public_key(:second)} y") })
      expect(run!).to have_attributes(state: "succeeded", summary: "laptop-2 is on db-1 now. laptop-2 is on web-1 now. The deploy key is off web-1 now.")
      expect(plays.to_h { [ _1[2], JSON.parse(_1[4])["ssh_keys_removed"] ] }).to eq("db-1.example.net" => [], "web-1.example.net" => [ gone ])
      expect(web.reload.deploy_key_owed?).to be(false)
    end

    it "goes on after a run that is under way, which may have begun before it was approved" do
      instance!("web-1")
      Runs.put_keys!(tenant: "shop", actor: operator).update_columns(state: "running")
      expect(own.put!).to have_attributes(root: "shop", state: "queued")
      expect(own.put!).to be_nil
    end

    it "starts for each tenant with an instance that is on and hasn't got it" do
      new_tenant!("payments")
      instance!("web-1")
      instance!("off-1", power_state: "off")
      Instance.create!(tenant: "payments", name: "pay-1", address: "module.pay-1", in_git: true, in_state: true, power_state: "on")
      own.put!
      expect(Run.where(job_type: "ssh_keys").pluck(:root)).to match_array(%w[payments shop])
      expect(own.put!).to be_nil
    end

    it "touches nothing while main lists a key that nobody added here, and takes the owner's word for it" do
      instance!("web-1")
      fake.join("shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{laptop}\",\n  \"#{public_key} worker\",\n  \"#{added} who\",\n]\n")
      own.update!(stranger: true)
      expect(lines(run!).last).to include("main lists a key that nobody added in this console (who): look at it in Settings, SSH keys. Nothing was changed")
      expect(plays).to be_empty
      SshKey.taken!([])
      SshKey.personal.where.not(id: own.id).delete_all # nor when it took every other's place
      own.update!(everywhere_at: Time.current)
      expect(lines(run!).last).to include("main lists a key that nobody added in this console")
      SshKey.create!(kind: "personal", name: "laptop", public_key: laptop.split.first(2).join(" "), fingerprint: Integrations::InstanceAccess.fingerprint(laptop))
      own.update!(everywhere_at: nil)
      own.known!(actor: operator)
      expect(own.everywhere_at).to be_present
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
    expect(run).to have_attributes(state: "failed", summary: "The deploy key is on web-1 now. old-1 is off: that's done once it's back. It wasn't changed on db-1: #{reach}.")
    expect([ db, web, old ].map { _1.reload.ssh_keys_note }).to eq([ reach, nil, "It's off" ])
    expect(Runs.put_owed_keys!("shop").parameters).to eq("tenant" => "shop")
    expect(Runs.put_owed_keys!("shop")).to be_nil # one is at it
    Run.where(state: "queued").delete_all
    OwedSshKeysJob.perform_now
    expect(Run.where(job_type: "ssh_keys", state: "queued").count).to eq(1)
    Run.where(state: "queued").delete_all
    db.update!(power_state: "off")
    expect(Runs.put_owed_keys!("shop")).to be_nil
    db.update!(power_state: "on")
    db.update!(deploy_key: key.merge("stranger" => true))
    expect(Runs.put_owed_keys!("shop")).to be_nil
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
    expect(web.reload.ssh_keys_note).to eq("The keys on web-1 weren't changed: read the log")
  end

  it "puts a key that was its old tenant's on an instance that moved before it was there" do
    new_tenant!("old", root_written: true)
    SshKey.create!(kind: "deploy", tenant: "old", name: "old", public_key: public_key(:second), fingerprint: console_key(:second), made_by_label: "jane@example.com", made_at: Time.current)
    fake.join("instance_web-1.deploy.pub").delete
    fake.join("old.tfvars").write(Generated::DeployKeyFile.new(tenant: "old", public_key: public_key(:second)).content)
    web = instance!("web-1", deploy_key: key.except("main_at"))
    good("web-1")
    expect(run!.state).to eq("succeeded")
    expect(web.reload.deploy_key_owed?).to be(false)
  end

  it "touches nothing with a key that nobody made here, or that isn't the one on main" do
    web = instance!("web-1", deploy_key: key.merge("stranger" => true))
    expect(run!.summary).to eq("Every instance had the deploy key already.")
    web.update!(deploy_key: key)
    on_main("#{public_key} x\n")
    run!
    expect(web.reload.ssh_keys_note).to eq("main has another deploy key for web-1")
    on_main("x\n")
    run!
    expect(web.reload.ssh_keys_note).to start_with("tf-config/tenants/shop/instance_web-1.deploy.pub isn't one public key")
    fake.join("instance_web-1.deploy.pub").delete
    run!
    expect(web.reload.ssh_keys_note).to eq("main has no deploy key for web-1")
    expect(plays).to be_empty
    # One that was the tenant's before, which main has in the tenant's file.
    fake.join("shop.tfvars").write(Generated::DeployKeyFile.new(tenant: "shop", public_key: public_key(:second)).content)
    SshKey.create!(kind: "deploy", tenant: "shop", name: "shop", public_key: public_key(:second), fingerprint: console_key(:second), made_by_label: "jane@example.com", made_at: Time.current)
    good("web-1")
    expect(run!.state).to eq("succeeded")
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
      expect(web.reload.ssh_keys.map { _1.values_at("name", "kind") }).to eq([ %w[laptop personal], %w[Console console], [ "its deploy key", "deploy" ] ])
      expect([ web.ssh_keys_read_at.present?, web.ssh_keys_unread ]).to eq([ true, nil ])
      expect(db.reload).to have_attributes(ssh_keys: [ include("fingerprint" => "SHA256:x") ], ssh_keys_read_at: nil, ssh_keys_unread: "Its keys can't be read: the run's log says why")
      expect(old.reload.ssh_keys_unread).to eq("It's off")
    end

    it "goes on with a rotation of the console's key once an instance that refused it lets it in again, and keeps any other note" do
      ConsoleKeyRotation.create!(state: "clearing", old_public_key: public_key(:third), old_fingerprint: console_key(:third), new_public_key: public_key, new_fingerprint: console_key)
      web, db = instance!("web-1", ssh_keys_note: Runs::Reach.words(:sign_in, "web-1").delete_suffix(".")), instance!("db-1", ssh_keys_note: "Can't reach db-1")
      expect(web.refuses_console?).to be(true)
      %w[web-1 db-1].each { answer(_1, "read", { changed: false, token: nil, keys: listed("#{public_key} x", "#{public_key(:third)} x") }) }
      expect(read!.state).to eq("succeeded")
      expect([ web, db ].map { _1.reload.ssh_keys_note }).to eq([ nil, "Can't reach db-1" ])
      expect([ ConsoleKeyRotationJob, ConsoleKeyRotation.current.in_turn(ConsoleKeyRotation.current.holding).map(&:name) ]).to match([ have_been_enqueued, %w[db-1 web-1] ])
    end

    it "keeps a tenant's key that it finds as the instance's own, and fails when it could read none" do
      web = instance!("web-1", deploy_key: nil)
      SshKey.create!(kind: "deploy", tenant: "shop", name: "shop", public_key: public_key(:second), fingerprint: console_key(:second))
      answer("web-1", "read", { changed: false, token: nil, keys: listed("#{public_key(:second)} x") })
      expect(read!.state).to eq("succeeded")
      expect(web.reload.deploy_key).to eq("public_key" => public_key(:second), "fingerprint" => console_key(:second))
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
end
