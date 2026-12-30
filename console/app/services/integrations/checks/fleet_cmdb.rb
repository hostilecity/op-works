module Integrations
  module Checks
    # Fleet Security through its operator API (Fleet Security ADR 0033; ADR 0015 here): the credential holds the scopes the
    # console uses (hosts:read, hosts:preregister, hosts:retire, and hosts:reenroll, which re-enrolls a rebuilt instance's
    # host and which the owner accepted on 2026-12-21, ADR 0015 as amended). The write scopes are proved without writing:
    # Fleet Security checks the scope before the body and before looking up a host, so a request with an empty body, or for a
    # host id that doesn't exist, answers 403 without the scope and 400, 422 or 404 with it, and changes nothing.
    class FleetCmdb < Check
      PROBE = "console-integration-check.invalid".freeze
      NO_HOST = 999_999_999_999_999_999 # 18 digits, as Fleet Security's routes allow, and no host's id
      USED = { "hosts:preregister" => [ "/hosts", {} ], "hosts:retire" => [ "/hosts/#{NO_HOST}/retire", { hostname: PROBE } ],
               "hosts:reenroll" => [ "/hosts/#{NO_HOST}/reenroll", {} ] }.freeze
      # Fleet Security fixes a credential's scopes when it is created, and Replace keeps them, so other scopes need a new
      # credential, which doesn't manage the hosts the old one pre-registered (its lineage; Fleet Security ADR 0033).
      NEW_CREDENTIAL = "Fleet Security fixes a credential's scopes when it is created, so create a new one there with hosts:read, hosts:preregister, hosts:retire " \
                       "and hosts:reenroll; the hosts the console pre-registered with the old one are then retired there by hand".freeze

      private

      def http = @http ||= Http.new(pin: @settings["certificate_sha256"], pinnable: true, beat: @beat)

      def checks
        stop("The API address is Fleet Security's public dashboard name: use its private agent hostname") if Catalog.public_dashboard?(@settings["url"], @settings["dashboard_url"])
        failed("Not guarded: #{Integrations::FleetCmdb::UNGUARDED}. Until then the fleet agent can't be installed") unless Catalog.public_dashboard_host(@settings)
        response = http.get("#{api}/hosts?hostname=#{PROBE}", headers: auth)
        case response.status
        when 200 then passed("Reads hosts through Fleet Security's operator API#{', its certificate the pinned one' if @settings['certificate_sha256']}")
        when 401 then stop("Fleet Security refused the credential: #{said(response, 'error', 'message')}")
        when 403 then stop("The credential lacks hosts:read: #{said(response, 'error', 'message')}")
        when 404 then stop("No operator API at this address: Fleet Security serves it on its private agent hostname (its ADR 0033)")
        else stop("Fleet Security answered #{said(response, 'error', 'message')}")
        end
        held = USED.keys.select { scope?(_1) }
        missing = USED.keys - held
        return passed("Holds #{USED.keys.to_sentence}, to pre-register, retire and re-enroll its own hosts") if missing.empty?

        failed("The credential lacks #{missing.to_sentence}#{REENROLL if missing.include?('hosts:reenroll')}. #{NEW_CREDENTIAL}")
      end

      # Why the console needs the high-risk scope (owner, 2026-12-21).
      REENROLL = " (a rebuilt instance's fleet agent keeps its host with it)".freeze

      # Whether Fleet Security let the request past its scope check. Anything but a 403 or a 404 for the probe's own reason
      # is a refusal the test can't read, so it stops.
      def scope?(scope)
        path, body = USED.fetch(scope)
        response = http.post("#{api}#{path}", body: body.to_json, headers: auth.merge("Content-Type" => "application/json"))
        return false if response.status == 403
        return true if [ 400, 404, 422 ].include?(response.status)

        stop("Fleet Security answered #{said(response, 'error', 'message')} when the test checked #{scope}")
      end

      def api = "#{@settings['url']}/api/operator/v1"

      def auth = { "Authorization" => "Bearer #{@credential}" }
    end
  end
end
