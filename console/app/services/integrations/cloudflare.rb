module Integrations
  # The DNS zones a VM's record can go in (VM-DNS-ZONE, ADR 0023 point 6): the ones the Cloudflare integration's last
  # check looked up by name and read DNS in, as that check recorded them (Checks::Cloudflare). Read from the integration
  # row, never from Cloudflare: the web app holds no credential.
  module Cloudflare
    # wildcard: whether it had a wildcard record then. tunneled: its hostnames that went through a tunnel, with their targets.
    Zone = Data.define(:name, :id, :wildcard, :tunneled) do
      def initialize(name:, id:, wildcard: false, tunneled: {}) = super
    end
    # What the last check found for Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE): when, the account, the Access
    # permissions it lacked, whether there is a One-time PIN login method, and the hostnames of the account's Access
    # applications. unlisted: whether Cloudflare gave another answer than a refusal to either read, so what is there and
    # what the token lacks isn't all known. Read from the integration row, never from Cloudflare.
    Access = Data.define(:checked_at, :account, :missing, :unlisted, :one_time_pin, :app_domains) do
      def ready? = missing.empty? && !unlisted && one_time_pin
    end

    module_function

    # The zones of the last check, when it passed and still speaks for the saved token, each still in the settings'
    # allowlist; nil when there is no such check.
    def zones(integration = Integration.for("cloudflare"))
      return nil unless checked?(integration)

      allowed = Array(integration.settings["zones"])
      integration.check_results.filter_map { _1["zone"] }.map { Zone.new(name: _1["name"], id: _1["id"], wildcard: _1["wildcard"] == "yes", tunneled: _1["tunneled"].to_h) }.select { allowed.include?(_1.name) }.sort_by(&:name)
    end

    # The zone a hostname's record goes in, or nil: the longest of those whose name it ends with. Where one zone is in another, as
    # staging.example.net in example.net, Cloudflare answers for the names of the longer one from that one alone.
    def zone_of(hostname) = zones.to_a.select { hostname.end_with?(".#{_1.name}") }.max_by { _1.name.length }

    # Cloudflare Access as the last check found it, or nil when there is no check of the saved token, or it couldn't
    # reach the Access reads (a check from before CLOUDFLARE-ACCESS-SERVICE, or one that stopped at the zones).
    def access(integration = Integration.for("cloudflare"))
      return nil unless integration.set_up? && integration.last_checked_at && integration.last_checked_at >= integration.credential_set_at

      results = Array(integration.check_results)
      account = results.find { _1["access_account"] }&.fetch("access_account")
      reads = results.select { _1["text"].to_s.match?(/\A(?:Optional: can't list|Optional: couldn't list|Lists) (?:Access applications|identity providers)/) }
      return nil unless account && reads.size == 2

      missing = [ Integrations::CloudflareAccess::APPS_PERMISSION, Integrations::CloudflareAccess::IDP_PERMISSION ].select { |permission| reads.any? { !_1["ok"] && _1["text"].include?(permission) } }
      Access.new(checked_at: integration.last_checked_at, account:, missing:, unlisted: reads.any? { _1["text"].start_with?("Optional: couldn't list") },
                 one_time_pin: results.any? { _1.dig("access_login", "onetimepin") == "yes" },
                 app_domains: results.filter_map { _1.dig("access_apps", "domains") }.flat_map { _1.split(",") })
    end

    # The account the zones are in, as the last passing check recorded it when the token could list its tunnels
    # (CLOUDFLARE-TUNNEL-SERVICE): where Terraform creates tunnels. nil without such a check, or when that optional check
    # failed: Cloudflare Tunnel is then refused, and nothing else.
    def account_id(integration = Integration.for("cloudflare"))
      return nil unless checked?(integration)

      integration.check_results.filter_map { _1.dig("account", "id") if _1["ok"] }.first
    end

    # Why Cloudflare Tunnel can't be installed while there is no account_id, or nil: the connection itself, or what the last
    # test found of the tunnels' account (Checks::Cloudflare#tunnel_access).
    def tunnel_refusal(integration = Integration.for("cloudflare"))
      return nil if account_id(integration)
      return "Cloudflare isn't set up: set it up in Settings, Integrations." unless integration.set_up?
      return refusal(integration) unless checked?(integration)

      found = integration.check_results.filter_map { _1["text"].to_s unless _1["ok"] }
      if found.any? { _1.start_with?(Checks::Cloudflare::NO_TUNNELS) }
        "The Cloudflare token lacks Account › Cloudflare Tunnel › Edit (Settings, Integrations shows it as not available): add it to the token, then test Cloudflare again."
      elsif found.any? { _1.start_with?(Checks::Cloudflare::NO_ONE_ACCOUNT) }
        "Cloudflare Tunnel needs every zone in Settings, Integrations to be in one Cloudflare account, and the last test couldn't tell which: check the zones, then test Cloudflare again."
      elsif found.any? { _1.start_with?(Checks::Cloudflare::NOT_LISTED) }
        "Cloudflare's tunnels couldn't be listed at the last test: test it again in Settings, Integrations."
      else
        "Cloudflare's last test didn't look for tunnels: test it again in Settings, Integrations."
      end
    end

    # Its last check passed, after the token now saved was set (a test running now doesn't hide it).
    def checked?(integration)
      return false unless integration.set_up? && integration.last_check_state == "passed"

      integration.last_checked_at >= integration.credential_set_at
    end

    # Why no zone can be offered, for Request VM, or nil when zones can be.
    def refusal(integration = Integration.for("cloudflare"))
      return nil if checked?(integration)
      tested = integration.last_checked_at && !(integration.credential_set_at&.after?(integration.last_checked_at)) # the token saved now
      return "Cloudflare's last connection test failed: fix it in Settings, Integrations, and test again." if tested && integration.last_check_state == "failed"

      "Cloudflare isn't checked yet: run its connection test in Settings, Integrations."
    end
  end
end
