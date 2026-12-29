require "rails_helper"

# What main says about keys, for the web app, and what a plan's instance is given (SSH-KEYS).
RSpec.describe "SSH keys from main and from plans" do
  let(:repo) { Pathname(Dir.mktmpdir).tap { _1.join("tf-config/generated/ssh_keys").mkpath } }
  let(:log) { instance_double(RunLog, console: nil) }
  let(:laptop) { "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "a" * 32 ].pack("Na*Na*") ].pack('m0')}" }

  after { FileUtils.rm_rf(repo) }

  def shared(*keys) = repo.join("tf-config/shared.tfvars").write("admin_ssh_public_keys = [\n#{keys.map { "  \"#{_1}\",\n" }.join}]\n")

  def on_main(key) = repo.join("tf-config/generated/ssh_keys/shop.tfvars").write(Generated::DeployKeyFile.new(tenant: "shop", public_key: key).content)

  def sync(tenant = "shop") = Runs::SshKeysSync.new(repo:, tenant:, log:).call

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

    it "knows since when main has the tenant's deploy key, and takes one that nobody made here for what it is" do
      tenant = new_tenant!("shop")
      shared
      key = SshKey.make!(tenant:, public_key:, actor: create(:operator))
      sync
      expect(key.reload.main_at).to be_nil
      on_main(public_key)
      sync
      expect(key.reload).to have_attributes(main_at: be_present, made_by_label: be_present)
      on_main(public_key(:second))
      sync
      expect(key.reload).to have_attributes(fingerprint: console_key(:second), made_by_label: nil, made_at: nil, used_at: nil)
      # One made since, which main hasn't got yet, stays.
      SshKey.make!(tenant:, public_key:, actor: create(:operator), replaces: console_key(:second))
      sync
      expect(key.reload).to have_attributes(fingerprint: console_key, main_at: nil)
      SshKey.delete_all
      sync
      expect(SshKey.deploy_of("shop").fingerprint).to eq(console_key(:second))
      repo.join("tf-config/generated/ssh_keys/shop.tfvars").delete
      sync
      expect(SshKey.deploy_of("shop")).to be_nil # only main had it
      sync
      made = SshKey.make!(tenant:, public_key:, actor: create(:operator))
      made.update!(main_at: Time.current)
      sync
      expect(made.reload.main_at).to be_nil
      made.update!(main_at: Time.current, removing_at: Time.current)
      sync
      expect(SshKey.deploy_of("shop")).to be_nil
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
