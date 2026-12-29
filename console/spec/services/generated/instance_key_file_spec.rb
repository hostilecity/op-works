require "rails_helper"

# An instance's deploy key in git (DEPLOY-KEY-INSTANCE), and what the writer lets become of it.
RSpec.describe Generated::InstanceKeyFile do
  let(:repo) { Pathname(Dir.mktmpdir).tap { _1.join("tf-config/tenants/shop").mkpath } }
  let(:path) { repo.join("tf-config/tenants/shop/instance_web-1.deploy.pub") }
  let(:writer) { Generated::Writer.new(repo.to_s) }

  before { new_tenant!("shop", root_written: true) }

  after { FileUtils.rm_rf(repo) }

  def file(pair = :first) = described_class.new(tenant: "shop", name: "web-1", public_key: public_key(pair))

  def refusal
    yield
    nil
  rescue Generated::Refused, ArgumentError => e
    e.message
  end

  it "is one line that reads back as the key, and nothing else is one" do
    expect(described_class.read(repo, "shop", "web-1")).to be_nil
    expect(writer.write(file)).to eq(:created)
    expect(path.read).to eq("#{public_key} web-1-deploy-key\n")
    expect(described_class.read(repo, "shop", "web-1")).to eq(public_key)
    [ "#{public_key} a\n#{public_key(:second)} b\n", "", "nonsense\n" ].each do |text|
      path.write(text)
      expect(refusal { described_class.read(repo, "shop", "web-1") }).to include("instance_web-1.deploy.pub isn't one public key, so web-1's deploy key can't be read")
    end
    path.delete
    path.make_symlink(repo.join("elsewhere"))
    expect(refusal { described_class.read(repo, "shop", "web-1") }).to include("isn't one public key")
  end

  it "takes the place of the key it names, and of no other" do
    writer.write(file)
    replacing = ->(fingerprint) { described_class.new(tenant: "shop", name: "web-1", public_key: public_key(:second), replaces: fingerprint) }
    expect(refusal { writer.write(replacing.(console_key(:third))) }).to include("has another key than the one that was approved")
    expect(writer.write(replacing.(console_key))).to eq(:updated)
    path.write("nonsense\n")
    expect(refusal { writer.write(replacing.(console_key)) }).to include("isn't one public key")
  end

  it "takes no other key's place, and goes when it is a key" do
    writer.write(file)
    expect(writer.write(file)).to eq(:unchanged)
    path.write("#{public_key} by-hand\n")
    expect(writer.write(file)).to eq(:updated)
    expect(refusal { writer.write(file(:second)) }).to include("has another key than the one that was approved")
    expect(writer.delete(file.path)).to eq(:deleted)
    path.write("nonsense\n")
    expect(refusal { writer.delete(file.path) }).to include("isn't one public key")
  end

  it "is a plain public key of an instance in a tenant the console knows" do
    [ { tenant: "nobody" }, { name: "Web 1" }, { public_key: "#{public_key} x" }, { public_key: "nonsense" } ].each do |wrong|
      expect(refusal { described_class.new(tenant: "shop", name: "web-1", public_key:, **wrong) }).to be_present, wrong.to_s
    end
    expect(file.declarations).to eq([])
  end
end
