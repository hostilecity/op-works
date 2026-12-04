module Integrations
  # The worker's HTTPS client for connection tests (FR-S.5): short timeouts, certificates verified unless an integration
  # accepts a self-signed one, no redirects followed (a credential is sent only to the address given), and a cap on what
  # it reads. Every failure becomes Unreachable with a message fit for the run log.
  class Http
    Response = Data.define(:status, :headers, :body) do
      def ok? = status.between?(200, 299)

      def json = JSON.parse(body)

      def header(name) = headers[name.downcase]
    end

    class Unreachable < StandardError; end

    TIMEOUT = 10
    MAX_BODY = 1_048_576

    def initialize(verify: true)
      @verify = verify
    end

    def get(url, headers: {}) = request(Net::HTTP::Get, url, headers:)

    def post(url, body:, headers: {}) = request(Net::HTTP::Post, url, headers:, body:)

    private

    def request(type, url, headers:, body: nil)
      uri = URI.parse(url)
      raise Unreachable, "refused to send a credential over plain http" unless uri.is_a?(URI::HTTPS)

      request = type.new(uri)
      { "User-Agent" => "op-works-console", "Accept" => "application/json" }.merge(headers).each { request[_1] = _2 }
      request.body = body if body
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.verify_mode = @verify ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE
      http.open_timeout = http.read_timeout = http.write_timeout = http.ssl_timeout = TIMEOUT
      http.start { |connection| read(connection.request(request)) }
    rescue OpenSSL::SSL::SSLError => e
      raise Unreachable, e.message.include?("certificate verify failed") ? "#{uri.host}'s certificate isn't trusted (#{e.message[/\(([^)]*)\)\z/, 1] || 'verify failed'})" : "TLS failed with #{uri.host}"
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout
      raise Unreachable, "#{uri.host} didn't answer within #{TIMEOUT} seconds"
    rescue SocketError, SystemCallError, IOError, EOFError => e
      raise Unreachable, "couldn't reach #{uri.host} (#{e.class.name.demodulize})"
    end

    def read(response)
      body = response.body.to_s
      raise Unreachable, "the answer was longer than #{MAX_BODY} bytes" if body.bytesize > MAX_BODY

      Response.new(status: response.code.to_i, headers: response.each_header.to_h, body:)
    end
  end
end
