module Integrations
  # What is connected through OPNsense now, and ending some of it (RAILS-CREATE, ADR 0026 section 5): a rule that is taken away
  # stops nothing that is open. It takes "Diagnostics: Show States" on top of what the key's user has, which the console never
  # asks for by itself: without it, the approval says that open connections last.
  #
  # OPNsense's own kill_states drops the "/" and ":" of what it is asked for (SanitizeFilter's query), so it can't tell one
  # port or network from another. So the states are listed, picked here, and each is ended by its own id.
  class OpnsenseStates
    class Failed < StandardError; end

    LIST = "/api/diagnostics/firewall/query_states".freeze
    ID = %r{\A[0-9a-f]+/[0-9a-f]+\z}

    def initialize(settings:, credential:, beat: -> { })
      @url = settings.fetch("url")
      @http = Http.new(pin: settings["certificate_sha256"], pinnable: true, beat:)
      @auth = { "Authorization" => "Basic #{Base64.strict_encode64(credential.to_s)}", "Content-Type" => "application/json" }
    end

    # Whether the key may, found by listing one.
    def allowed?
      list("", 1)
      true
    rescue Failed, Http::Unreachable
      false
    end

    # Ends what is open to these ports of an address, from a network (nil: from anywhere), but for the networks that another rule
    # still lets in (except). Returns how many states it ended.
    def end_between!(address:, ports:, protocol:, from: nil, except: [])
      wanted = protocol.downcase.split("/")
      source, kept = from && IPAddr.new(from), Array(except).map { IPAddr.new(_1) }
      found = list([ from, address ].compact.join(" "), 9999).select do |state|
        [ state["dst_addr"], state["nat_addr"] ].include?(address) && wanted.include?(state["proto"].to_s.downcase) && port?(ports, state["dst_port"]) && (source.nil? || inside?(source, state["src_addr"])) &&
          kept.none? { inside?(_1, state["src_addr"]) }
      end
      ids = found.map { _1["id"].to_s }.grep(ID).uniq
      ids.each { post("/api/diagnostics/firewall/del_state/#{_1}", {}) }
      ids.size
    end

    private

    def list(phrase, count)
      rows = post(LIST, { current: 1, rowCount: count, searchPhrase: phrase })["rows"]
      rows.is_a?(Array) ? rows.grep(Hash) : raise(Failed, "OPNsense listed no states")
    end

    def port?(ports, port) = ports.any? { |range| Range.new(*range.split(":").map(&:to_i).minmax).cover?(port.to_i) }

    def inside?(source, address)
      source.include?(IPAddr.new(address.to_s))
    rescue IPAddr::Error
      false
    end

    def post(path, body)
      response = @http.post("#{@url}#{path}", body: body.to_json, headers: @auth)
      raise Failed, "OPNsense answered HTTP #{response.status} for its open connections" unless response.ok?

      JSON.parse(response.body.to_s).then { _1.is_a?(Hash) ? _1 : raise(Failed, "OPNsense's answer about its open connections can't be read") }
    rescue JSON::ParserError
      raise Failed, "OPNsense's answer about its open connections can't be read"
    end
  end
end
