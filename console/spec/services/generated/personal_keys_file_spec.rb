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
    expect { described_class.read(repo) }.to raise_error(Generated::Refused, /isn't as the console wrote it, so nobody knows which keys belong on the instances/)
  end

  it "never writes an empty list, a key twice, or anything but a plain public key with a plain name" do
    [ [], nil, [ lines.first, "#{public_key} again" ], [ "from=\"x\" #{lines.first}" ], [ "#{public_key} a\"b" ], [ "#{public_key} ${x}" ], [ public_key ], [ "#{public_key} a\nb" ] ].each do |wrong|
      expect { described_class.new(lines: wrong) }.to raise_error(ArgumentError), wrong.inspect
    end
  end

  describe "before anything is planned" do
    let(:file) { repo.join(described_class::PATH) }
    let(:content) { described_class.new(lines:).content }

    def shared(*keys) = repo.join("tf-config/shared.tfvars").write("a = 1\nadmin_ssh_public_keys = [\n#{keys.map { "  \"#{_1}\", # x\n" }.join}]\n")

    def refusal
      described_class.check!(repo)
      nil
    rescue Generated::Refused => e
      e.message
    end

    it "takes its own list, beside the same one in shared.tfvars or alone, and an older commit's from there" do
      file.write(content)
      expect(refusal).to be_nil
      shared(*lines)
      expect(refusal).to be_nil
      file.delete
      expect(refusal).to be_nil
    end

    it "refuses one that is missing, empty or changed by hand, also with a checksum made to fit" do
      expect(refusal).to start_with("tf-config/generated/ssh_keys.tfvars is missing, so nobody knows")
      shared
      expect(refusal).to include("is missing")
      body = content.split("\n\n", 2).last
      [ "admin_ssh_public_keys = []\n", "", content.sub("laptop", "lapdog"), Generated::Header.wrap("admin_ssh_public_keys = []\n"), Generated::Header.wrap(described_class.body_of([])), Generated::Header.wrap("#{body}vsphere_server = \"x\"\n"),
        Generated::Header.wrap(body.sub("#{public_key} laptop", "from=\\\"x\\\" #{public_key} laptop")) ].each do |text|
        file.write(text)
        expect(refusal).to start_with("tf-config/generated/ssh_keys.tfvars isn't as the console wrote it"), text
      end
      file.delete
      repo.join("elsewhere").write(content)
      file.make_symlink(repo.join("elsewhere"))
      expect(refusal).to include("is missing")
    end

    it "refuses two lists that aren't the same" do
      file.write(content)
      [ lines.first(1), lines.reverse, [ *lines, "#{public_key(:third)} x" ], [] ].each do |other|
        shared(*other)
        expect(refusal).to eq("tf-config/shared.tfvars and tf-config/generated/ssh_keys.tfvars list different SSH keys. Make them the same in a pull request."), other.inspect
      end
    end
  end
end
