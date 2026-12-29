require "rails_helper"

# The console's own public key in Terraform's list of who may sign in (CONSOLE-SSH-KEY).
RSpec.describe Runs::ConsoleKey do
  subject(:key) { described_class.new(VmAccessSupport.pair(:first).first) }

  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:owners) { "ssh-ed25519 #{'A' * 68} jane@example.com" }
  let(:own) { "#{public_key} homelab-console-worker" }

  after { FileUtils.rm_rf(dir) }

  def files(*texts) = texts.each_with_index.map { |text, i| dir.join("#{i}.tfvars").tap { _1.write(text) }.to_s }

  def added(*texts) = key.arguments(files(*texts)).then { |found| found.empty? ? nil : JSON.parse(found.sole.delete_prefix("-var=admin_ssh_public_keys=")) }

  it "adds it after the keys git lists, comments and all, in the file Terraform reads last" do
    expect(key.fingerprint).to eq(console_key)
    expect(added("a = 1\nadmin_ssh_public_keys = [\n  # \"not this one\"\n  \"#{owners}\", // nor this: \"x\"\n]\n")).to eq([ owners, own ])
    expect(added("admin_ssh_public_keys = []")).to eq([ own ])
    expect(added("a = 1\n")).to eq([ own ])
    expect(added(%(admin_ssh_public_keys = ["other"]), "admin_ssh_public_keys = [\"#{owners}\"]\n", "b = 2")).to eq([ owners, own ])
  end

  it "adds nothing when git lists it already, whatever its comment, and adds the one that replaces it" do
    listed = "admin_ssh_public_keys = [ \"#{owners}\", \"#{public_key} by hand\" ]"
    expect(added(listed)).to be_nil
    expect(described_class.new(VmAccessSupport.pair(:second).first).arguments(files(listed)).sole).to include(owners, public_key(:second))
  end

  it "refuses a list it can't read, which it would replace, and a key it can't read" do
    [ "admin_ssh_public_keys = concat([], [])", "admin_ssh_public_keys = [ var.x ]", %(admin_ssh_public_keys = [ "${x}" ]), %("admin_ssh_public_keys" = [ "a" ]) ].each do |text|
      expect { added(text) }.to raise_error(Runs::Failure, /isn't a plain list of keys in git, so the console can't add its own: nothing was planned/), text
    end
    expect { described_class.new("not a key") }.to raise_error(Runs::Failure, /can't be read: test it in Settings, Integrations/)
  end

  it "refuses a key the Settings test would, and output that isn't a key" do
    weak = Dir.mktmpdir { |folder| system("ssh-keygen", "-q", "-t", "rsa", "-b", "1024", "-N", "", "-f", "#{folder}/key", exception: true).then { File.read("#{folder}/key") } }
    expect { described_class.new(weak) }.to raise_error(Runs::Failure, "the Instance access key can't be used: A 1024-bit RSA key is too weak: use Ed25519, or RSA of 3072 bits or more. Nothing was planned")
    allow(Integrations::Checks::VmAccess).to receive(:public_key).and_return("Warning: something")
    expect { described_class.new("x") }.to raise_error(Runs::Failure, /Warning: keys aren't accepted/)
  end

  it "says whether an instance is made with it, from its first boot's data" do
    made = ->(data) { { "change" => { "after" => data } } }
    boot = ->(text) { made.("extra_config" => { "guestinfo.userdata" => [ text ].pack("m0") }) }
    expect(key.given?(boot.("ssh_authorized_keys:\n  - #{own}\n"))).to be(true)
    expect(key.given?(boot.("ssh_authorized_keys:\n  - #{owners}\n"))).to be(false)
    expect([ key.given?(made.({})), key.given?(made.(nil)) ]).to eq([ true, true ])
  end

  # No instance on main changes: the list goes to first boot's data alone, which Terraform ignores on one that exists. The
  # second is modules/vm's own test (tests/first_boot.tftest.hcl).
  describe "main's own files" do
    it "has a list it can read" do
      shared, keys = Rails.root.join("../tf-config/shared.tfvars").to_s, Rails.root.join("../tf-config/generated/ssh_keys.tfvars")
      expect(described_class.listed([ shared ])).to eq(described_class.listed([ keys ])) # for the release before the file (SSH-KEYS)
      expect { Generated::PersonalKeysFile.check!(Pathname(keys).join("../../..")) }.not_to raise_error
      expect(key.arguments([ shared, keys.to_s ]).sole).to include("op-works-admin", own)
      expect(Generated::Header.state(keys.read)).to eq(:intact)
      expect(Generated::PersonalKeysFile.new(lines: described_class.listed([ keys ])).content).to eq(keys.read)
    end

    it "uses the list only in cloud-init, whose output only modules/vm takes, as data it ignores once the instance exists" do
      Rails.root.join("../tf-config").glob("{tenants,projects}/*/instance_*.tf").each do |path|
        text = path.read
        uses = text.scan(/^.*var\.admin_ssh_public_keys.*$/).map(&:squish)
        expect(uses).to all(eq("ssh_keys = var.admin_ssh_public_keys").or(match(/\Assh_keys = concat\(var\.admin_ssh_public_keys, \[for key in fileset\(path\.module, "instance_[a-z0-9-]+\.deploy\.pub"\) : /))), path.to_s
        expect(text.scan(/source\s*=\s*"\.\.\/\.\.\/modules\/cloud-init"/).size).to eq(uses.size), path.to_s
        expect(text.scan(/^.*_cloud_init(?:\[each\.key\])?\.\w+.*$/).map(&:squish)).to all(match(/\Aguestinfo = module\.\S+\.guestinfo\z/)), path.to_s
      end
      vm = Rails.root.join("../tf-config/modules/vm/main.tf").read
      expect(vm.scan(/^(?!\s*#).*var\.guestinfo.*$/).map(&:squish)).to all(match(/\A(?:extra_config = |"guestinfo\.)/))
      expect(vm).to match(/ignore_changes = \[extra_config,/)
    end
  end
end
