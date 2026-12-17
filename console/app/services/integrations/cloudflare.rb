module Integrations
  # The DNS zones a VM's record can go in (VM-DNS-ZONE, ADR 0023 point 6): the ones the Cloudflare integration's last
  # check looked up by name and read DNS in, as that check recorded them (Checks::Cloudflare). Read from the integration
  # row, never from Cloudflare: the web app holds no credential.
  module Cloudflare
    Zone = Data.define(:name, :id)

    module_function

    # The zones of the last check, when it passed and still speaks for the saved token, each still in the settings'
    # allowlist; nil when there is no such check.
    def zones(integration = Integration.for("cloudflare"))
      return nil unless checked?(integration)

      allowed = Array(integration.settings["zones"])
      integration.check_results.filter_map { _1["zone"] }.map { Zone.new(name: _1["name"], id: _1["id"]) }.select { allowed.include?(_1.name) }.sort_by(&:name)
    end

    # The account the zones are in, as the last passing check recorded it when the token could list its tunnels
    # (CLOUDFLARE-TUNNEL-SERVICE): where Terraform creates tunnels. nil without such a check, or when that optional check
    # failed: Cloudflare Tunnel is then refused, and nothing else.
    def account_id(integration = Integration.for("cloudflare"))
      return nil unless checked?(integration)

      integration.check_results.filter_map { _1.dig("account", "id") if _1["ok"] }.first
    end

    # Its last check passed, after the token now saved was set (a test running now doesn't hide it).
    def checked?(integration)
      return false unless integration.set_up? && integration.last_check_state == "passed"

      integration.last_checked_at >= integration.credential_set_at
    end

    # Why no zone can be offered, for Request VM, or nil when zones can be.
    def refusal(integration = Integration.for("cloudflare"))
      return nil if checked?(integration)
      return "Cloudflare's last connection test failed: fix it in Settings, Integrations, and test again." if integration.last_check_state == "failed"

      "Cloudflare isn't checked yet: run its connection test in Settings, Integrations."
    end
  end
end
