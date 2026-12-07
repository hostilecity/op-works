module Integrations
  module Checks
    # OPNsense through its API (ADR 0016, FR-6.1): the key reads what the network project changes (filter rules, aliases
    # and port forwards) and is refused what it never needs (the system's status and firmware), so its user holds the
    # firewall privileges only (NFR-1). Reads only: nothing in OPNsense changes.
    class Opnsense < Check
      USED = { "firewall rules" => "/api/firewall/filter/search_rule", "aliases" => "/api/firewall/alias/search_item",
               "port forwards" => "/api/firewall/d_nat/search_rule" }.freeze
      UNWANTED = { "system status" => "/api/core/system/status", "firmware" => "/api/core/firmware/status" }.freeze

      def self.secrets(credential, name) = { name => credential, "#{name}_basic" => Base64.strict_encode64(credential.to_s) }

      private

      def http = @http ||= Http.new(pin: @settings["certificate_sha256"], pinnable: true, beat: @beat)

      def checks
        readable = USED.select do |what, path|
          response = http.get("#{@settings['url']}#{path}", headers: auth)
          case response.status
          when 200 then true
          when 401 then stop("OPNsense refused the key: check the key and secret, and that the user is enabled")
          when 403 then false
          when 404 then what == "port forwards" ? false : stop("No #{what} API at this address: is it OPNsense's web address?")
          else stop("OPNsense answered #{said(response, 'message')} for #{what}")
          end
        end
        unreadable = USED.keys - readable.keys
        if unreadable.empty?
          passed("Reads firewall rules, aliases and port forwards#{', its certificate the pinned one' if @settings['certificate_sha256']}")
        else
          failed("The key's user can't read #{unreadable.to_sentence}: give it the Firewall: Rules, Aliases and NAT privileges")
        end
        extra = UNWANTED.select { |_, path| http.get("#{@settings['url']}#{path}", headers: auth).status == 200 }.keys
        extra.empty? ? passed("Refused the system and firmware APIs") : failed("The key can also read #{extra.to_sentence}: limit its user to the firewall privileges (NFR-1)")
      end

      def auth = { "Authorization" => "Basic #{Base64.strict_encode64(@credential.to_s)}" }
    end
  end
end
