module Integrations
  # OPNsense's aliases, read-only (ACCESS-EGRESS, FR-6.5): for the daily sync, and before a change adds a rule to one
  # (Runs::ReachWork). Only on the worker. Raises Runs::Failure with why they can't be read, or Http::Unreachable.
  class OpnsenseAliases
    SEARCH = "/api/firewall/alias/search_item?current=1&rowCount=-1".freeze

    def initialize(integration, credential, beat:)
      @settings = integration.settings
      @credential = credential
      @beat = beat
    end

    # Every alias, as OPNsense's API has it.
    def rows
      http = Http.new(pin: @settings["certificate_sha256"], beat: @beat)
      response = http.get("#{@settings['url']}#{SEARCH}", headers: { "Authorization" => "Basic #{Base64.strict_encode64(@credential)}" })
      raise Runs::Failure.new("error", "OPNsense refused the console's key (HTTP #{response.status})") if [ 401, 403 ].include?(response.status)
      raise Runs::Failure.new("error", "OPNsense answered HTTP #{response.status} for its aliases") unless response.ok?

      rows = JSON.parse(response.body.to_s)["rows"]
      rows.is_a?(Array) ? rows : raise(Runs::Failure.new("error", "OPNsense's alias list had no rows"))
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "OPNsense's alias list isn't JSON")
    end
  end
end
