module Integrations
  module Checks
    # fleet-cmdb through its operator API (fleet-cmdb ADR 0033, proposed): the credential reads hosts. fleet-cmdb fixes a
    # credential's scopes when it issues one, so there is nothing more here to prove.
    class FleetCmdb < Check
      PROBE = "console-integration-check.invalid".freeze

      private

      def http = @http ||= Http.new(pin: @settings["certificate_sha256"], pinnable: true, beat: @beat)

      def checks
        response = http.get("#{@settings['url']}/api/operator/v1/hosts?hostname=#{PROBE}", headers: { "Authorization" => "Bearer #{@credential}" })
        case response.status
        when 200 then passed("Reads hosts through fleet-cmdb's operator API#{', its certificate the pinned one' if @settings['certificate_sha256']}")
        when 401, 403 then failed("fleet-cmdb refused the credential: #{said(response, 'error', 'message')}")
        when 404 then failed("No operator API at this address: fleet-cmdb serves it on its private agent hostname once its ADR 0033 is built")
        else failed("fleet-cmdb answered #{said(response, 'error', 'message')}")
        end
      end
    end
  end
end
