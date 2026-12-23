module Integrations
  # The HTTPS client for connection tests on the worker (FR-S.5), and for the web app's unauthenticated release checks
  # (FR-1.5, with a shorter timeout; it never sends a credential there):
  # - certificates verified, or pinned by SHA-256 fingerprint for a self-signed host
  # - no redirects followed, so a credential is sent only to the address given
  # - no compression; the body is read as a stream, stopped at MAX_BODY and at an overall deadline (review R73-4)
  # Every failure, including an answer that isn't the expected JSON, becomes Unreachable with a message fit for the log.
  class Http
    class Unreachable < StandardError; end

    Response = Data.define(:status, :headers, :body) do
      def ok? = status.between?(200, 299)

      def json
        JSON.parse(body)
      rescue JSON::ParserError
        raise Unreachable, "the answer (HTTP #{status}) wasn't JSON"
      end

      def header(name) = headers[name.downcase]
    end

    TIMEOUT = 10 # per connect and per read
    DEADLINE = 30 # for a whole request
    MAX_BODY = 1_048_576

    # pin: the server certificate's SHA-256 fingerprint ("AB:CD:…"); when given, that certificate alone is accepted.
    # beat: called before each request, so a run of slow requests still shows the worker alive.
    # pinnable: the integration has a fingerprint field, so an untrusted certificate's error says to pin it.
    # timeout: seconds per connect, handshake and read; a web request passes less than the worker's default.
    def initialize(pin: nil, pinnable: false, beat: -> { }, timeout: TIMEOUT)
      @pin = pin
      @timeout = timeout
      @pinnable = pinnable
      @beat = beat
    end

    def get(url, headers: {}) = request(Net::HTTP::Get, url, headers:)

    def head(url, headers: {}) = request(Net::HTTP::Head, url, headers:)

    def post(url, body:, headers: {}) = request(Net::HTTP::Post, url, headers:, body:)

    def put(url, body:, headers: {}) = request(Net::HTTP::Put, url, headers:, body:)

    def patch(url, body:, headers: {}) = request(Net::HTTP::Patch, url, headers:, body:)

    def delete(url, headers: {}) = request(Net::HTTP::Delete, url, headers:)

    # GET to a file, streamed, with no size limit: a backup to restore (P5-RUNS). Returns the response, whose body is
    # read (to MAX_BODY) only when it isn't a success. A transfer may take as long as a large file needs.
    def download(url, to:, headers: {})
      uri = URI.parse(url)
      raise Unreachable, "refused to send a credential over plain http" unless uri.is_a?(URI::HTTPS)

      @beat.call
      request = Net::HTTP::Get.new(uri)
      { "User-Agent" => "op-works-console", "Accept-Encoding" => "identity" }.merge(headers).each { request[_1] = _2 }
      connection(uri, verify: @pin.nil?).start do |http|
        http.request(request) do |response|
          return read(response, monotonic + DEADLINE) unless response.is_a?(Net::HTTPSuccess)

          beaten = monotonic
          File.open(to, "wb", 0o600) do |file|
            response.read_body do |chunk|
              file.write(chunk)
              (beaten = monotonic) && @beat.call if monotonic - beaten > 30 # the worker is alive, without a write per chunk
            end
          end
          return Response.new(status: response.code.to_i, body: "", headers: {})
        end
      end
    rescue OpenSSL::SSL::SSLError => e
      raise Unreachable, untrusted(uri, e)
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout
      raise Unreachable, "#{uri.host} didn't answer within #{@timeout} seconds"
    rescue SocketError, SystemCallError, IOError => e
      raise Unreachable, "couldn't reach #{uri.host} (#{e.class.name.demodulize})"
    end

    # A certificate's SHA-256 fingerprint, as "AB:CD:…".
    def self.fingerprint(certificate) = OpenSSL::Digest::SHA256.hexdigest(certificate.to_der).upcase.scan(/../).join(":")

    # The certificate a host presents, read on a TLS connection that sends nothing. Raises Unreachable.
    # Unverified on purpose: it only reads the certificate, to compare it with a pin before anything is sent.
    def self.peer_certificate(host, port = 443)
      new.send(:connection, URI::HTTPS.build(host:, port:), verify: false).start { _1.peer_cert } or raise Unreachable, "#{host} presented no certificate"
    rescue OpenSSL::SSL::SSLError, SocketError, SystemCallError, IOError, Net::OpenTimeout => e
      raise Unreachable, "couldn't read #{host}'s certificate (#{e.class.name.demodulize})"
    end

    private

    def request(type, url, headers:, body: nil)
      uri = URI.parse(url)
      raise Unreachable, "refused to send a credential over plain http" unless uri.is_a?(URI::HTTPS)

      @beat.call
      request = type.new(uri)
      { "User-Agent" => "op-works-console", "Accept" => "application/json", "Accept-Encoding" => "identity" }.merge(headers).each { request[_1] = _2 }
      request.body = body if body
      connection(uri, verify: @pin.nil?).start do |http|
        check_pin(http, uri) if @pin
        deadline = monotonic + DEADLINE
        http.request(request) { |response| return read(response, deadline) }
      end
    rescue OpenSSL::SSL::SSLError => e
      raise Unreachable, untrusted(uri, e)
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout
      raise Unreachable, "#{uri.host} didn't answer within #{@timeout} seconds"
    rescue Net::HTTPBadResponse, Net::ProtocolError, Zlib::Error
      raise Unreachable, "#{uri.host} gave an answer that isn't HTTP"
    rescue SocketError, SystemCallError, IOError, EOFError => e
      raise Unreachable, "couldn't reach #{uri.host} (#{e.class.name.demodulize})"
    end

    def connection(uri, verify:)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      # A pinned host's certificate is checked against the pin before anything is sent (check_pin), not against a CA.
      http.verify_mode = verify ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE
      http.open_timeout = http.read_timeout = http.write_timeout = http.ssl_timeout = @timeout || TIMEOUT
      http
    end

    def check_pin(http, uri)
      presented = http.peer_cert && self.class.fingerprint(http.peer_cert)
      return if presented && ActiveSupport::SecurityUtils.secure_compare(presented, @pin)

      raise Unreachable, "#{uri.host}'s certificate (SHA-256 #{presented || 'none'}) isn't the pinned one: nothing was sent"
    end

    def untrusted(uri, error)
      return "TLS failed with #{uri.host}" unless error.message.include?("certificate verify failed")

      reason = error.message[/\(([^)]*)\)\z/, 1] || "verify failed"
      return "#{uri.host}'s certificate isn't trusted (#{reason})" unless @pinnable

      presented = begin
        self.class.fingerprint(self.class.peer_certificate(uri.host, uri.port))
      rescue Unreachable
        nil
      end
      "#{uri.host}'s certificate isn't trusted (#{reason})#{"; its SHA-256 fingerprint is #{presented}: pin it if that is your host's" if presented}"
    end

    def read(response, deadline)
      body = +""
      response.read_body do |chunk|
        body << chunk
        raise Unreachable, "the answer was longer than #{MAX_BODY} bytes" if body.bytesize > MAX_BODY
        raise Unreachable, "#{response.uri&.host || 'the host'} took longer than #{DEADLINE} seconds to answer" if monotonic > deadline
      end
      Response.new(status: response.code.to_i, headers: response.each_header.to_h, body:)
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
