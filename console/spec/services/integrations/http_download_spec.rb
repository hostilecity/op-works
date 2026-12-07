require "rails_helper"

# Downloads for restores and restore tests (P5-RUNS): streamed to a 0600 file, refused over http, errors in words.
RSpec.describe Integrations::Http do
  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:url) { "https://storage.googleapis.com/storage/v1/b/b/o/x?alt=media" }

  after { FileUtils.rm_rf(dir) }

  it "streams a success to a private file, and gives a refusal's answer without writing one" do
    stub_request(:get, url).to_return(status: 200, body: "dump bytes")
    expect(described_class.new.download(url, to: dir.join("a")).status).to eq(200)
    expect([ dir.join("a").read, dir.join("a").stat.mode & 0o777 ]).to eq([ "dump bytes", 0o600 ])
    stub_request(:get, url).to_return(status: 403, body: "{\"error\":{}}")
    expect(described_class.new.download(url, to: dir.join("b")).status).to eq(403)
    expect(dir.join("b")).not_to exist
  end

  it "says why it couldn't download, and never sends over plain http" do
    expect { described_class.new.download("http://example.com/x", to: dir.join("c")) }.to raise_error(described_class::Unreachable, "refused to send a credential over plain http")
    { Net::OpenTimeout => "storage.googleapis.com didn't answer within", SocketError => "couldn't reach storage.googleapis.com (SocketError)",
      OpenSSL::SSL::SSLError => "TLS failed with storage.googleapis.com" }.each do |error, message|
      stub_request(:get, url).to_raise(error)
      expect { described_class.new.download(url, to: dir.join("c")) }.to raise_error(described_class::Unreachable, /\A#{Regexp.escape(message)}/)
    end
  end
end
