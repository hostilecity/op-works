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
      expect(SshKey.personal).to be_empty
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
      shared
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
      expect(web.reload.deploy_key).to match("public_key" => public_key(:second), "fingerprint" => console_key(:second), "main_at" => be_present, "stranger" => true)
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

    it "keeps a tenant's key from before as each instance's own, where it is on one" do
      new_tenant!("shop")
      shared
      SshKey.create!(kind: "deploy", tenant: "shop", name: "shop", public_key:, fingerprint: console_key, made_by_label: "jane@example.com", made_at: Time.utc(2026, 12, 28, 9), main_at: Time.current)
      web, db = %w[web-1 db-1].map { |name| Instance.create!(tenant: "shop", name:, address: "module.#{name}", in_git: true, in_state: true) }
      web.update!(ssh_keys: [ { "fingerprint" => console_key } ])
      sync
      expect([ web, db ].map { _1.reload.deploy_key }).to eq([ { "public_key" => public_key, "fingerprint" => console_key, "by" => "jane@example.com", "at" => "2026-12-28T09:00:00Z" }, nil ])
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
