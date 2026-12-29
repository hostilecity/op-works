require "rails_helper"

# The keys on every instance, in git (SSH-KEYS, ADR 0013).
RSpec.describe Generated::PersonalKeysFile do
  let(:repo) { Pathname(Dir.mktmpdir).tap { _1.join("tf-config/generated").mkpath } }
  let(:lines) { [ "#{public_key} laptop", "#{public_key(:second)} homelab-console-worker" ] }

  after { FileUtils.rm_rf(repo) }

  it "reads back what it writes, and refuses one that isn't the console's, or none" do
    expect { described_class.read(repo) }.to raise_error(Generated::Refused)
    expect(Generated::Writer.new(repo).write(described_class.new(lines:))).to eq(:created)
    expect(described_class.read(repo)).to eq(lines)
    repo.join(described_class::PATH).write("admin_ssh_public_keys = []\n")
    expect { described_class.read(repo) }.to raise_error(Generated::Refused, /isn't as the console wrote it, so its keys can't be changed here/)
  end

  it "never writes an empty list, a key twice, or anything but a plain public key with a plain name" do
    [ [], nil, [ lines.first, "#{public_key} again" ], [ "from=\"x\" #{lines.first}" ], [ "#{public_key} a\"b" ], [ "#{public_key} ${x}" ], [ public_key ], [ "#{public_key} a\nb" ] ].each do |wrong|
      expect { described_class.new(lines: wrong) }.to raise_error(ArgumentError), wrong.inspect
    end
  end
end
