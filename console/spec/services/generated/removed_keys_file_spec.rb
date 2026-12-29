require "rails_helper"

# The keys that were taken off every instance, in git (SSH-KEYS, ADR 0013).
RSpec.describe Generated::RemovedKeysFile do
  let(:repo) { Pathname(Dir.mktmpdir).tap { _1.join("tf-config/generated").mkpath } }
  let(:entry) { { "fingerprint" => console_key, "name" => "jane's: \"key\"", "on" => "2026-12-28" } }

  after { FileUtils.rm_rf(repo) }

  it "reads back what it writes, whatever a key is called and with none left, and nothing where there is no file" do
    expect(described_class.read(repo)).to eq([])
    writer = Generated::Writer.new(repo.to_s)
    entries = [ entry, entry.merge("fingerprint" => console_key(:second)) ]
    expect(writer.write(described_class.new(keys: entries))).to eq(:created)
    expect(described_class.read(repo)).to eq(entries)
    expect(writer.write(described_class.new(keys: []))).to eq(:updated)
    expect(described_class.read(repo)).to eq([])
    repo.join(described_class::PATH).write("removed: []\n")
    expect { described_class.read(repo) }.to raise_error(Generated::Refused, /isn't as the console wrote it/)
  end

  it "takes only a fingerprint and a date" do
    { "fingerprint" => "SHA256:x", "on" => "today" }.each { |field, wrong| expect { described_class.new(keys: [ entry.merge(field => wrong) ]) }.to raise_error(ArgumentError) }
    expect([ described_class.new(keys: []).declarations, described_class.new(keys: []).name ]).to eq([ [], "ssh_keys_removed" ])
  end
end
