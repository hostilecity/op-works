require "rails_helper"

# The connection tests' HTTPS client against a real TLS server on localhost (P1-INTEGRATIONS; reviews R73-4, R73-5):
# certificate pinning, no credential sent to a host that fails it, the body cap and the deadline while streaming.
RSpec.describe Integrations::Http do
  # Real Net::HTTP: WebMock defers the connection until a request is sent, so it has no certificate to pin. Only the
  # server on localhost below is reached.
  around do |example|
    WebMock.disable!
    example.run
  ensure
    WebMock.enable!
    WebMock.disable_net_connect!(allow_localhost: true)
  end

  let(:key) { OpenSSL::PKey::RSA.new(2048) }
  let(:certificate) do
    OpenSSL::X509::Certificate.new.tap do |cert|
      cert.version = 2
      cert.serial = 1
      cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=localhost")
      cert.public_key = key.public_key
      cert.not_before = 1.hour.ago
      cert.not_after = 1.day.from_now
      cert.sign(key, OpenSSL::Digest.new("SHA256"))
    end
  end
  let(:fingerprint) { described_class.fingerprint(certificate) }
  let(:received) { Queue.new }

  # A one-connection-at-a-time HTTPS server; `answer` writes the response for each request it reads.
  def serve(answer)
    tcp = TCPServer.new("127.0.0.1", 0)
    context = OpenSSL::SSL::SSLContext.new.tap { _1.cert = certificate; _1.key = key }
    server = OpenSSL::SSL::SSLServer.new(tcp, context)
    thread = Thread.new do
      loop do
        socket = server.accept
        request = +""
        request << socket.readpartial(4096) until request.include?("\r\n\r\n")
        received << request
        answer.call(socket)
      rescue OpenSSL::SSL::SSLError, EOFError, Errno::ECONNRESET, Errno::EPIPE, IOError
        nil
      ensure
        socket&.close rescue nil # rubocop:disable Style/RescueModifier
      end
    end
    yield "https://localhost:#{tcp.addr[1]}/"
  ensure
    thread&.kill
    tcp&.close
  end

  def ok(body = "{}") = ->(socket) { socket.write("HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}") }

  it "talks to a host whose certificate matches the pin, asking for no compression" do
    serve(ok('{"a":1}')) do |url|
      response = described_class.new(pin: fingerprint).get(url, headers: { "Authorization" => "Bearer secret-token" })
      expect(response).to have_attributes(status: 200, ok?: true)
      expect(response.json).to eq("a" => 1)
      expect(received.pop).to include("Authorization: Bearer secret-token", "Accept-Encoding: identity")
    end
  end

  it "sends nothing to a host whose certificate isn't the pinned one" do
    serve(ok) do |url|
      expect { described_class.new(pin: ([ "AB" ] * 32).join(":")).get(url, headers: { "Authorization" => "Bearer secret-token" }) }
        .to raise_error(described_class::Unreachable, "localhost's certificate (SHA-256 #{fingerprint}) isn't the pinned one: nothing was sent")
      expect(received).to be_empty
    end
  end

  it "refuses an untrusted certificate without a pin, giving its fingerprint only where it can be pinned, and sends nothing" do
    serve(ok) do |url|
      expect { described_class.new(pinnable: true).get(url, headers: { "Authorization" => "Bearer secret-token" }) }
        .to raise_error(described_class::Unreachable, /\Alocalhost's certificate isn't trusted \(.+\); its SHA-256 fingerprint is #{fingerprint}: pin it/)
      expect { described_class.new.get(url, headers: { "Authorization" => "Bearer secret-token" }) }
        .to raise_error(described_class::Unreachable, /\Alocalhost's certificate isn't trusted \([^)]+\)\z/)
      expect(received).to be_empty
    end
  end

  it "still refuses, without a fingerprint, when the certificate can't be read again" do
    serve(ok) do |url|
      client = described_class.new(pinnable: true)
      allow(described_class).to receive(:peer_certificate).and_raise(described_class::Unreachable)
      expect { client.get(url) }.to raise_error(described_class::Unreachable, /\Alocalhost's certificate isn't trusted \([^)]+\)\z/)
    end
  end

  it "stops reading at the body cap, and at the deadline, while the answer streams" do
    stub_const("Integrations::Http::MAX_BODY", 10)
    serve(ok("x" * 100)) do |url|
      expect { described_class.new(pin: fingerprint).get(url) }.to raise_error(described_class::Unreachable, "the answer was longer than 10 bytes")
    end
    stub_const("Integrations::Http::DEADLINE", 0.2)
    drip = ->(socket) { socket.write("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n"); 20.times { socket.write("x"); socket.flush; sleep 0.05 } }
    serve(drip) do |url|
      expect { described_class.new(pin: fingerprint).get(url) }.to raise_error(described_class::Unreachable, /took longer than 0.2 seconds/)
    end
  end

  it "reads a host's certificate without sending anything, and says when it can't" do
    serve(ok) do |url|
      port = URI(url).port
      expect(described_class.fingerprint(described_class.peer_certificate("localhost", port))).to eq(fingerprint)
      expect(received).to be_empty
    end
    expect { described_class.peer_certificate("localhost", 1) }.to raise_error(described_class::Unreachable, /couldn't read localhost's certificate/)
  end

  it "beats before each request" do
    beats = 0
    serve(ok) { |url| 2.times { described_class.new(pin: fingerprint, beat: -> { beats += 1 }).get(url) } }
    expect(beats).to eq(2)
  end
end
