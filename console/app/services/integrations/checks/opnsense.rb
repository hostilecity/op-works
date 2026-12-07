module Integrations
  module Checks
    # OPNsense through its API (ADR 0016, FR-6.1): the key reaches what the network project changes and is refused what
    # it never needs, so its user holds the firewall privileges only (NFR-1). Nothing in OPNsense changes: OPNsense
    # answers 401 for a bad key, and 403 for a key whose user lacks the privilege, before it reads a request.
    class Opnsense < Check
      # OPNsense 26.x's names for what the network project uses (review R128-4).
      PRIVILEGES = '"Firewall: Rules [new]", "Firewall: Alias: Edit" and "Firewall: NAT: Destination NAT"'.freeze
      READS = { "firewall rules" => "/api/firewall/filter/search_rule", "port forwards" => "/api/firewall/d_nat/search_rule" }.freeze
      # A GET to a write endpoint: 403 without "Firewall: Alias: Edit"; with it, OPNsense refuses the method and writes
      # nothing. "Firewall: Aliases" alone only reads, and the apply would fail.
      ALIAS_EDIT = "/api/firewall/alias/set_item".freeze
      UNWANTED = { "system status" => "/api/core/system/status", "firmware" => "/api/core/firmware/status" }.freeze

      # The credential, each half (Terraform gets them apart, review R128-6) and its basic-auth form, all masked.
      def self.secrets(credential, name)
        key, secret = credential.to_s.split(":", 2)
        { name => credential, "#{name}_key" => key, "#{name}_secret" => secret, "#{name}_basic" => Base64.strict_encode64(credential.to_s) }.compact
      end

      private

      def http = @http ||= Http.new(pin: @settings["certificate_sha256"], pinnable: true, beat: @beat)

      def checks
        missing = READS.reject { |what, path| reads?(what, path) }.keys
        missing << "aliases (edit)" if get(ALIAS_EDIT).status == 403
        if missing.empty?
          passed("Reads firewall rules and port forwards, and may edit aliases#{', its certificate the pinned one' if @settings['certificate_sha256']}")
        else
          failed("The key's user can't reach #{missing.to_sentence}: give it #{PRIVILEGES}")
        end
        refused
      end

      def reads?(what, path)
        response = get(path)
        case response.status
        when 200 then true
        when 401 then stop("OPNsense refused the key: check the key and secret, and that the user is enabled")
        when 403 then false
        when 404
          stop("This OPNsense has no destination NAT API: port forwards need OPNsense 26.1 or later (OQ-8)") if what == "port forwards"
          stop("No #{what} API at this address: is it OPNsense's web address?")
        else stop("OPNsense answered #{said(response, 'message')} for #{what}")
        end
      end

      # Each unwanted API must answer 403; 200 is a key that reaches too far, and anything else can't be read (R128-5).
      def refused
        answers = UNWANTED.transform_values { get(_1).status }
        reached = answers.select { |_, status| status == 200 }.keys
        unclear = answers.reject { |_, status| [ 200, 403 ].include?(status) }
        return failed("The key can also read #{reached.to_sentence}: limit its user to #{PRIVILEGES} (NFR-1)") if reached.any?
        return failed("Couldn't tell whether the key reaches #{unclear.keys.to_sentence}: OPNsense answered HTTP #{unclear.values.uniq.join(', ')}") if unclear.any?

        passed("Refused the system and firmware APIs")
      end

      def get(path) = http.get("#{@settings['url']}#{path}", headers: auth)

      def auth = { "Authorization" => "Basic #{Base64.strict_encode64(@credential.to_s)}" }
    end
  end
end
