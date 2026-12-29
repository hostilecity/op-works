require "rails_helper"

# What main says about keys, for the web app, and what a plan's instance is given (SSH-KEYS).
RSpec.describe "SSH keys from main and from plans" do
  let(:repo) { Pathname(Dir.mktmpdir).tap { _1.join("tf-config/generated/ssh_keys").mkpath } }
  let(:log) { instance_double(RunLog, console: nil) }
  let(:laptop) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "a" * 32 ].pack("Na*Na*") ].pack('m0')}" }

  after { FileUtils.rm_rf(repo) }

  def shared(*keys) = repo.join("tf-config/shared.tfvars").write("admin_ssh_public_keys = [\n#{keys.map { "  \"#{_1}\",\n" }.join}]\n")

  def on_main(text) = repo.join("tf-config/tenants/shop/instance_web-1.deploy.pub").tap { _1.dirname.mkpath }.write(text)

  def sync(tenant = "shop", **) = Runs::SshKeysSync.new(repo:, tenant:, log:, **).call

  describe Runs::SshKeysSync do
    it "records the personal keys by their comments, without the console's own, and forgets one that is gone" do
      vm_access!
      shared("#{laptop} laptop", "#{public_key} homelab-console-worker", public_key(:second))
      sync
      expect(SshKey.personal.pluck(:name, :public_key)).to match_array([ [ "Unnamed", public_key(:second) ], [ "laptop", laptop ] ])
      shared("#{laptop} jane@laptop")
      sync("legacy/fleet")
      expect(SshKey.personal.pluck(:name)).to eq([ "jane@laptop" ])
      repo.join("tf-config/shared.tfvars").delete
      sync
      expect(SshKey.personal.count).to eq(1) # no list says nothing of who is gone
      expect(log).to have_received(:console).with(/weren't recorded: .*ssh_keys\.tfvars is missing/)
    end

    it "takes main's list of removed keys, and believes no plan that read main before one was" do
      shared("#{laptop} laptop")
      file = repo.join("tf-config/generated/ssh_keys_removed.yml").tap { _1.dirname.mkpath }
      entry = { "fingerprint" => console_key(:third), "name" => "old", "on" => "2026-12-28" }
      file.write(Generated::RemovedKeysFile.new(keys: [ entry, entry.merge("fingerprint" => Integrations::InstanceAccess.fingerprint(laptop)) ]).content)
      sync
      expect(RemovedSshKey.pluck(:name)).to eq(%w[old]) # the other is on main's list of keys, which counts
      before = 1.minute.ago
      file.delete
      RemovedSshKey.create!(fingerprint: Integrations::InstanceAccess.fingerprint(laptop), name: "laptop", removed_on: Date.current)
      SshKey.personal.delete_all
      sync(now: before)
      expect([ SshKey.personal.count, RemovedSshKey.count ]).to eq([ 0, 2 ])
      sync(now: 1.minute.from_now)
      expect([ SshKey.personal.pluck(:name), RemovedSshKey.count ]).to eq([ %w[laptop], 0 ])
    end

    it "takes neither of the console's two keys for a person's while its key is being rotated" do
      vm_access!
      shared("#{laptop} laptop", "#{public_key} homelab-console-worker")
      sync
      ConsoleKeyRotation.create!(state: "putting", old_public_key: public_key, old_fingerprint: console_key, new_public_key: public_key(:second), new_fingerprint: console_key(:second))
      shared("#{laptop} laptop", "#{public_key} homelab-console-worker", "#{public_key(:second)} homelab-console-worker")
      sync
      expect(SshKey.personal.pluck(:name, :stranger)).to eq([ [ "laptop", false ] ])
    end

    it "leaves what it had when main's list can't be read, and says why" do
      shared("#{laptop} laptop")
      sync
      repo.join("tf-config/shared.tfvars").write("admin_ssh_public_keys = var.x\n")
      sync
      shared("not-a-key")
      sync
      expect(log).to have_received(:console).with(/\AThe SSH keys on main weren't recorded: /).twice
      expect(SshKey.personal.count).to eq(1)
    end

    it "knows since when main has an instance's deploy key, takes another for one nobody made, and forgets one that is gone" do
      new_tenant!("shop", root_written: true)
      shared("#{laptop} laptop")
      web = Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1", in_git: true, in_state: true, deploy_key: { "public_key" => public_key, "fingerprint" => console_key, "by" => "jane@example.com" })
      sync # one that was the tenant's stays, though main hasn't its file
      expect(web.reload.deploy_key).to include("by" => "jane@example.com").and(satisfy { !_1.key?("main_at") })
      on_main("#{public_key} web-1-deploy-key\n")
      sync
      expect(web.reload.deploy_key).to include("by" => "jane@example.com", "main_at" => be_present)
      on_main("#{public_key(:second)} x\n")
      sync(now: 1.minute.ago) # a plan that began before main had the first
      expect(web.reload.deploy_key["fingerprint"]).to eq(console_key)
      sync
      expect(web.reload.deploy_key).to match("public_key" => public_key(:second), "fingerprint" => console_key(:second), "main_at" => be_present, "stranger" => true, "instead_of" => [ console_key ])
      on_main("#{public_key(:third)} x\n")
      sync # a second one: neither was approved but the first
      expect(web.reload.deploy_key).to include("fingerprint" => console_key(:third), "instead_of" => [ console_key ])
      repo.join("tf-config/tenants/shop/instance_web-1.deploy.old").write(Generated::OldKeysFile.new(tenant: "shop", name: "web-1", keys: [ { "fingerprint" => console_key, "on" => "2026-12-28" } ]).content)
      sync # also for a console whose database is older than that
      expect(web.reload.old_deploy_keys).to eq([ console_key ])
      on_main("not a key\n")
      sync
      expect(log).to have_received(:console).with(/instance_web-1.deploy.pub isn't one public key, so web-1's deploy key can't be read/)
      repo.join("tf-config/tenants/shop/instance_web-1.deploy.pub").delete
      sync
      expect(web.reload.deploy_key).to be_nil
    end

    it "leaves an instance alone that is being moved or renamed, whose key's file has the other name or tenant already" do
      new_tenant!("shop")
      shared
      own = { "public_key" => public_key, "fingerprint" => console_key, "by" => "jane@example.com", "main_at" => "2026-12-28T09:00:00Z" }
      web, db = %w[web-1 db-1].map { |name| Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true, deploy_key: own) }
      allow(ChangeRequest).to receive(:moving_names).with("shop").and_return(%w[web-1])
      allow(ChangeRequest).to receive(:renames_unsettled).and_return(%w[db-1])
      now = Time.current
      sync(now:, names: %w[app-1])
      expect([ web, db ].map { _1.reload.deploy_key }).to eq([ own, own ])
      expect(ChangeRequest).to have_received(:renames_unsettled).with("shop", seen: %w[app-1], since: now)
      # A move that ended after the plan had read main.
      allow(ChangeRequest).to receive_messages(moving_names: [], renames_unsettled: %w[db-1])
      move = ChangeRequest.new(root: "shop", kind: "move", title: "x", state: "applied", merge_sha: "a" * 40, target_path: "tf-config/tenants/shop/instance_web-1.tf", files: [ {} ], **ChangeRequest.requested_by(create(:operator)))
      move.save!(validate: false)
      move.update_columns(target_path: "tf-config/tenants/shop/instance_web-1.tf", updated_at: now + 1)
      sync(now:)
      expect(web.reload.deploy_key).to eq(own)
      sync(now: now + 2)
      expect(web.reload.deploy_key).to be_nil
    end

    it "knows a key that a merged change put on main, though its apply failed" do
      new_tenant!("shop", root_written: true)
      shared
      web = Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1", in_git: true, in_state: true)
      key = { "public_key" => public_key, "by" => "jane@example.com", "at" => "2026-12-28T09:00:00Z" }
      ChangeRequest.create!(root: "shop", kind: "deploy_key", title: "x", state: "failed", failure: "x", merge_sha: "a" * 40, merged_at: Time.current, files: [ InstanceKey.file(tenant: "shop", name: "web-1", key:) ], **ChangeRequest.requested_by(create(:operator)))
      on_main("#{public_key} web-1-deploy-key\n")
      sync
      expect(web.reload.deploy_key).to include("by" => "jane@example.com", "main_at" => be_present).and(satisfy { !_1.key?("stranger") })
    end

    it "keeps a tenant's key from before as each instance's own, where it is on one" do
      new_tenant!("shop")
      shared
      SshKey.create!(kind: "deploy", tenant: "shop", name: "shop", public_key:, fingerprint: console_key, made_by_label: "jane@example.com", made_at: Time.utc(2026, 12, 28, 9), main_at: Time.current)
      web, db = %w[web-1 db-1].map { |name| Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true) }
      web.update!(ssh_keys: [ { "fingerprint" => console_key } ])
      sync
      expect([ web, db ].map { _1.reload.deploy_key }).to eq([ { "public_key" => public_key, "fingerprint" => console_key, "by" => "jane@example.com", "at" => "2026-12-28T09:00:00Z" }, nil ])
      new_tenant!("blog")
      moved = Instance.create!(tenant: "blog", name: "app-1", address: "module.app-1", in_git: true, in_state: true, ssh_keys: [ { "fingerprint" => console_key } ])
      sync("blog") # it kept shop's when it moved
      expect(moved.reload.deploy_key).to include("fingerprint" => console_key)
    end
  end

  it "takes main's first list as it is, and says of one that comes later that nobody added it here" do
    list = ->(*lines) { repo.join("tf-config/generated/ssh_keys.tfvars").write(Generated::PersonalKeysFile.new(lines:).content) }
    list.("#{public_key} laptop")
    sync
    list.("#{public_key} laptop", "#{public_key(:second)} other")
    sync
    expect(SshKey.personal.map { [ _1.name, _1.stranger ] }).to eq([ [ "laptop", false ], [ "other", true ] ])
    SshKey.personal.last.update!(stranger: false)
    sync
    expect(SshKey.personal.where(stranger: true)).to be_empty
  end

  describe "what is a new console's list" do
    let(:operator) { create(:operator) }

    def list(*lines) = repo.join("tf-config/generated/ssh_keys.tfvars").write(Generated::PersonalKeysFile.new(lines:).content)

    def keys = SshKey.personal.map { [ _1.name, _1.stranger ] }

    it "is taken once, so another key in place of every one there is still nobody's" do
      list("#{public_key} laptop")
      sync
      expect(AuditEvent.where(action: "ssh_keys.taken").sole).to have_attributes(actor_label: "system", changeset: { "fingerprints" => [ console_key ] })
      list("#{public_key(:second)} laptop")
      sync
      expect(keys).to eq([ [ "laptop", true ] ])
      expect(SshKey.unknown([ "#{public_key(:second)} laptop" ])).to eq("#{public_key(:second)} laptop")
      expect(AuditEvent.where(action: "ssh_keys.taken").count).to eq(1)
    end

    it "isn't what a console has that recorded keys before there was a mark" do
      SshKey.create!(kind: "personal", name: "laptop", public_key:, fingerprint: console_key)
      list("#{public_key(:second)} other")
      sync
      expect(keys).to eq([ [ "other", true ] ])
      expect(SshKey).to be_taken
    end

    it "lets keys be added once shared.tfvars has no list, and not before" do
      shared("#{public_key} laptop")
      list("#{public_key} laptop")
      sync
      expect(SshKey).not_to be_addable
      repo.join("tf-config/shared.tfvars").write("a = 1\n")
      2.times { sync }
      expect(AuditEvent.where(action: "ssh_keys.addable").count).to eq(1)
    end

    it "knows the console's earlier key once that is replaced, and gives it to no instance" do
      vm_access!
      lines = [ "#{laptop} laptop", "#{public_key} homelab-console-worker" ]
      list(*lines)
      2.times { sync }
      expect([ keys, AuditEvent.where(action: "ssh_keys.console").count ]).to eq([ [ [ "laptop", false ] ], 1 ])
      SshKey.create!(kind: "personal", name: "homelab-console-worker", public_key:, fingerprint: console_key, stranger: true, everywhere_at: Time.current)
      allow(Integrations::InstanceAccess).to receive(:current).and_return(nil) # its last test failed
      sync
      expect(keys).to eq([ [ "laptop", false ] ])
      allow(Integrations::InstanceAccess).to receive(:current).and_return(console_key(:second))
      expect(SshKey.unknown(lines)).to be_nil # before main is read again too
      sync
      expect(keys).to eq([ [ "homelab-console-worker", false ], [ "laptop", false ] ])
      expect(SshKey.personal.first).to have_attributes(earlier_console?: true, everywhere_at: nil)
      expect(SshKey.unknown(lines)).to be_nil
      expect(SshKey.without_earlier([ *lines, "odd" ])).to eq([ lines.first, "odd" ])
      given = Runs::ConsoleKey.new(VmAccessSupport.pair(:second).first).arguments([ repo.join("tf-config/generated/ssh_keys.tfvars") ]).sole
      expect(given).to include(laptop, public_key(:second))
      expect(given).not_to include(public_key)
      list(*lines, "#{public_key(:second)} new")
      expect(Runs::ConsoleKey.new(VmAccessSupport.pair(:second).first).arguments([ repo.join("tf-config/generated/ssh_keys.tfvars") ]).sole).not_to include(public_key)
    end

    # The owner's own key may have been the one the console signed in with, at some time.
    it "never takes a person's key that main had from the start for the console's earlier one" do
      list("#{public_key} laptop", "#{laptop} homelab-console-worker")
      vm_access! # with the laptop's key
      sync
      expect(keys).to eq([ [ "homelab-console-worker", false ] ])
      allow(Integrations::InstanceAccess).to receive(:current).and_return(nil)
      Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, console_key:)
      expect(SshKey.console_was?(console_key)).to be(true)
      [ nil, console_key(:second) ].each do |own|
        allow(Integrations::InstanceAccess).to receive(:current).and_return(own)
        expect(SshKey.earlier_console?(console_key)).to be(false)
        sync
        expect(SshKey.personal.map(&:name)).to include("laptop")
        expect(Runs::ConsoleKey.new(VmAccessSupport.pair(:second).first).arguments([ repo.join("tf-config/generated/ssh_keys.tfvars") ]).sole).to include(public_key)
      end
    end

    it "takes none for an earlier one before main's list was taken" do
      Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, console_key:)
      expect(SshKey.without_earlier([ "#{public_key} laptop" ], own: console_key(:second))).to eq([ "#{public_key} laptop" ])
      list("#{public_key} laptop")
      sync
      expect(keys).to eq([ [ "laptop", false ] ])
    end

    it "knows an earlier one by an instance made with it, and by a change that was approved with it" do
      list("#{laptop} laptop")
      sync
      Instance.create!(tenant: "legacy/fleet", name: "web-1", address: "module.web-1", in_git: true, in_state: true, console_key:)
      expect(SshKey.console_was?(console_key)).to be(true)
      expect(SshKey.console_was?(console_key(:second))).to be(false)
      write = { "name" => "db-1", "network" => "private", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" }
      ChangeRequest.propose!(root: "legacy/fleet", title: "Request db-1", files: [ { "write" => write } ], actor: operator).update_columns(console_key: console_key(:second))
      expect(SshKey.console_was?(console_key(:second))).to be(true)
    end

    it "knows a key that a merged change carries, and one just applied" do
      list("#{public_key} laptop")
      sync
      new_tenant!("shop", root_written: true)
      expect(SshKey).to be_addable
      change = SshKey.add!(name: "second", public_key: public_key(:second), actor: operator)
      list("#{public_key} laptop", "#{public_key(:second)} second")
      sync
      expect(keys.last).to eq([ "second", true ]) # not merged, so someone else put it there
      change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: Time.current)
      expect(SshKey.unknown([ "#{public_key(:second)} second" ])).to be_nil
      sync
      expect(SshKey.personal.last).to have_attributes(name: "second", stranger: false, made_by_label: operator.email, everywhere_at: nil)
      change.update_columns(state: "applied")
      SshKey.personal.last.destroy! # as a plan of main from before it does
      sync
      expect(SshKey.personal.last).to have_attributes(stranger: false, everywhere_at: be_present)
      change.update_columns(merged_at: 2.days.ago)
      SshKey.personal.last.destroy!
      sync
      expect(keys.last).to eq([ "second", true ]) # taken off since, and put back by hand
    end
  end

  describe Runs::InstanceKeys do
    def given(text) = described_class.of({ "change" => { "after" => { "extra_config" => { "guestinfo.userdata" => [ text ].pack("m0") } } } }, console: console_key, deploy: public_key(:second), tenant: "shop")

    it "names every key its first boot has, his first, then the console's and the tenant's" do
      keys = [ "#{public_key(:second)} shop-deploy-key", "#{public_key} homelab-console-worker", "#{laptop} laptop", "#{laptop.sub('YWFh', 'YmJi')}" ]
      expect(given("#cloud-config\n#{{ 'users' => [ 'default', { 'name' => 'engineer', 'ssh_authorized_keys' => keys } ] }.to_yaml}").map { _1.values_at("name", "kind") })
        .to eq([ %w[laptop personal], %w[Unnamed personal], %w[Console console], %w[shop deploy] ])
    end

    it "says nothing when the plan doesn't" do
      expect(described_class.of({ "change" => { "after" => {} } }, console: "x")).to be_nil
      [ "#cloud-config\nusers: []\n", "just words", "a: [", "users: [ { ssh_authorized_keys: [ 'one' ] } ]" ].each { expect(given(_1)).to be_nil, _1 }
    end
  end
end
