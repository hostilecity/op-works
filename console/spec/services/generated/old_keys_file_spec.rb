require "rails_helper"

# The deploy keys that were taken off an instance, in git (DEPLOY-KEY-INSTANCE).
RSpec.describe Generated::OldKeysFile do
  let(:repo) { Pathname(Dir.mktmpdir).tap { _1.join("tf-config/tenants/shop").mkpath } }
  let(:path) { repo.join("tf-config/tenants/shop/instance_web-1.deploy.old") }
  let(:keys) { [ { "fingerprint" => console_key, "on" => "2026-12-28" }, { "fingerprint" => console_key(:second), "on" => "2026-12-29" } ] }

  before { new_tenant!("shop", root_written: true) }

  after { FileUtils.rm_rf(repo) }

  def file(**) = described_class.new(tenant: "shop", name: "web-1", keys:, **)

  it "reads back what it writes, nothing where there is no file, and none that somebody edited" do
    expect(described_class.read(repo, "shop", "web-1")).to eq([])
    writer = Generated::Writer.new(repo.to_s)
    expect(writer.write(file)).to eq(:created)
    expect(described_class.read(repo, "shop", "web-1")).to eq(keys)
    path.write("#{path.read}#{console_key(:third)} 2026-12-29\n")
    expect { described_class.read(repo, "shop", "web-1") }.to raise_error(Generated::Refused, /instance_web-1.deploy.old isn't as the console wrote it/)
    expect { writer.write(file) }.to raise_error(Generated::Refused, /edited by hand/)
    path.delete
    path.make_symlink(repo.join("elsewhere"))
    expect { described_class.read(repo, "shop", "web-1") }.to raise_error(Generated::Refused)
  end

  it "takes only fingerprints with a date, of an instance the console knows" do
    [ { tenant: "nobody" }, { name: "Web 1" }, { keys: [ { "fingerprint" => "SHA256:x", "on" => "2026-12-28" } ] }, { keys: [ { "fingerprint" => console_key, "on" => "2026-12-28\nx" } ] } ].each do |wrong|
      expect { file(**wrong) }.to raise_error(ArgumentError)
    end
    expect(file.declarations).to eq([])
  end
end
