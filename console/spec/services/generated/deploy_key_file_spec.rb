require "rails_helper"

# A tenant's deploy key in git (SSH-KEYS, ADR 0013).
RSpec.describe Generated::DeployKeyFile do
  let(:file) { described_class.new(tenant: "shop", public_key:) }
  let(:repo) { Pathname(Dir.mktmpdir).tap { _1.join("tf-config/generated").mkpath } }
  let(:path) { repo.join("tf-config/generated/ssh_keys/shop.tfvars") }

  after { FileUtils.rm_rf(repo) }

  it "has the public half under the console's header, and reads back as it was" do
    new_tenant!("shop")
    writer = Generated::Writer.new(repo)
    expect(described_class.read(repo, "shop")).to be_nil
    expect([ writer.write(file), writer.write(file) ]).to eq(%i[created unchanged])
    expect(path.read).to end_with(%(\ndeploy_ssh_public_keys = ["#{public_key} shop-deploy-key"]\n))
    expect([ described_class.read(repo, "shop"), file.name, file.declarations ]).to eq([ public_key, "shop", [] ])
    expect(writer.delete(file.path)).to eq(:deleted)
  end

  it "is read only as the console wrote it, and written only for a tenant that is there" do
    path.dirname.mkpath
    [ file.content.sub("shop-deploy-key", "another"), "deploy_ssh_public_keys = [\"#{public_key} shop-deploy-key\"]\n", Generated::Header.wrap("deploy_ssh_public_keys = []\n") ].each do |text|
      path.write(text)
      expect { described_class.read(repo, "shop") }.to raise_error(Generated::Refused, /isn't as the console wrote it, so shop's deploy key can't be read/)
    end
    path.delete
    path.make_symlink("/etc/hostname")
    expect { described_class.read(repo, "shop") }.to raise_error(Generated::Refused)
    path.delete
    expect { Generated::Writer.new(repo).write(file) }.to raise_error(Generated::Refused, /The console writes only/)
  end

  it "takes a public key without a comment, for a new tenant's name" do
    [ { tenant: "legacy/shop", public_key: }, { tenant: "shop", public_key: "#{public_key} me" }, { tenant: "shop", public_key: "x" } ].each { |values| expect { described_class.new(**values) }.to raise_error(ArgumentError) }
  end
end
