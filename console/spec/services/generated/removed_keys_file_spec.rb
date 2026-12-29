require "rails_helper"

# The keys that were removed, in git (SSH-KEYS, ADR 0013).
RSpec.describe Generated::RemovedKeysFile do
  let(:repo) { Pathname(Dir.mktmpdir) }
  let(:entry) { { "fingerprint" => console_key, "name" => "shop's: \"key\"", "tenant" => "shop", "on" => "2026-12-28" } }

  after { FileUtils.rm_rf(repo) }

  it "reads back what it writes, whatever a key is called, and nothing where there is no file" do
    expect(described_class.read(repo)).to eq([])
    entries = [ entry, entry.merge("fingerprint" => console_key(:second), "tenant" => nil) ]
    FileUtils.mkdir_p(repo.join("tf-config/generated"))
    expect(Generated::Writer.new(repo).write(described_class.new(keys: entries))).to eq(:created)
    expect(described_class.read(repo)).to eq(entries)
    repo.join(described_class::PATH).write("removed: []\n")
    expect { described_class.read(repo) }.to raise_error(Generated::Refused, /isn't as the console wrote it/)
  end

  it "takes only a fingerprint, a new tenant's name and a date" do
    { "fingerprint" => "SHA256:x", "tenant" => "legacy/fleet", "on" => "today" }.each do |field, wrong|
      expect { described_class.new(keys: [ entry.merge(field => wrong) ]) }.to raise_error(ArgumentError)
    end
  end
end
