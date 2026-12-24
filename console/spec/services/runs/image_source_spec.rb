require "rails_helper"

# What the repository's own images/ gives a build (UBI-TEMPLATE); spec/jobs/image_build_job_spec.rb has the builds.
RSpec.describe Runs::ImageSource do
  it "has Ubuntu's CD image key, the one its fingerprint names" do
    packets = Rails.root.join("../images/keys/ubuntu-cdimage.gpg").binread
    expect(packets.getbyte(0)).to eq(0x99) # a public key packet with a two-byte length
    length = packets.byteslice(1, 2).unpack1("n")
    # An OpenPGP v4 key's fingerprint is the SHA-1 of its packet.
    expect(Digest::SHA1.hexdigest(packets.byteslice(0, 3 + length)).upcase).to eq(described_class::Ubuntu::FINGERPRINT)
  end

  it "never attaches Ubuntu Pro in an image: every clone would share its token (ADR 0022)" do
    files = Rails.root.glob("../images/**/*").select(&:file?).reject { _1.extname.in?(%w[.md .py .gpg]) }
    expect(files.size).to be > 10
    expect(files.select { |file| file.read.lines.any? { !_1.strip.start_with?("#") && _1.match?(/\bpro\s+attach\b/) } }).to eq([])
  end
end
