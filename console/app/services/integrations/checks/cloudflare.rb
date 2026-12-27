module Integrations
  module Checks
    # Cloudflare with an API token (NFR-1): it is active, looks each allowed zone up by name (Zone Read, which modules/vm's
    # cloudflare_zone data source needs: VM-DNS-ZONE), reads DNS in it, and sees no other zone. Each zone it reads DNS in
    # is recorded with its result, name and ID, for Request VM to offer (Integrations::Cloudflare). Cloudflare Tunnel
    # (CLOUDFLARE-TUNNEL-SERVICE, ADR 0003's amendment): the zones' one account is recorded, and its tunnels listed.
    #
    # Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, ADR 0025 point 3): optional, as Tunnel's, so a token without the Access
    # permissions still passes for DNS and Request instance keeps its zones; only Cloudflare Access is refused (its
    # install dialog names the permission). In the zones' account, it lists Access applications
    # (Access: Apps and Policies) and identity providers (Access: Identity Providers Read), writing nothing. It records the
    # account, the applications' hostnames (for the Protect dialog to refuse one made outside op-works) and whether there
    # is a One-time PIN login method, for the install dialog. Listing can't tell Read from Edit without writing, so Apps
    # and Policies Edit is proven by the first apply.
    class Cloudflare < Check
      API = "https://api.cloudflare.com/client/v4".freeze
      MAX_PAGES = 5
      # How the ways Cloudflare Tunnel is missing begin (Integrations::Cloudflare.tunnel_refusal). NOT_LISTED: Cloudflare gave
      # another answer than a refusal, which says nothing of the token or its zones.
      NO_ONE_ACCOUNT = "Optional: can't tell which one account the zones are in".freeze
      NO_TUNNELS = "Optional: can't list Cloudflare Tunnels in the zones' account".freeze
      NOT_LISTED = "Optional: couldn't list Cloudflare Tunnels".freeze

      private

      def checks
        verify = get("/user/tokens/verify")
        stop("Cloudflare refused the token: #{said(verify, 'errors', 0, 'message')}") unless verify.ok? && verify.json.dig("result", "status") == "active"
        expires = verify.json.dig("result", "expires_on")
        @expires_at = Time.zone.parse(expires) if expires.present?
        passed("The token is active#{", until #{@expires_at.to_date.iso8601}" if @expires_at}")

        zones = visible_zones
        wanted = @settings["zones"]
        wanted.each do |name|
          id = zones[name]
          next failed("Can't see the zone #{name}") unless id
          next failed("Can't look zone #{name} up by name: give the token Zone Read") unless found_by_name?(name, id)

          records = get("/zones/#{id}/dns_records?name=#{CGI.escape("*.#{name}")}")
          records.ok? ? passed("Reads DNS in #{name}", "zone" => { "name" => name, "id" => id, "wildcard" => ("yes" if wildcard?(records, name)), "tunneled" => tunneled(id) }.compact) : failed("Can't read DNS in #{name}: #{said(records, 'errors', 0, 'message')}")
        end
        extra = zones.keys - wanted
        extra.empty? ? passed("Sees no zone outside #{wanted.join(', ')}") : failed("Can also see #{extra.first(5).join(', ')}: limit the token to the instances' zones (NFR-1)")
        access_checks
        tunnel_access(wanted.filter_map { zones[_1] })
      end

      # Whether it answers for every name in the zone that has no record of its own (HOSTNAME-FIELD): the read that proves
      # the token reads DNS there asks for that record, so it costs none more.
      def wildcard?(records, zone) = Array(records.json["result"]).any? { _1["name"] == "*.#{zone}" && %w[A AAAA CNAME].include?(_1["type"]) }

      # The zone's hostnames that go through a tunnel, and which: { hostname => the record's target }, for Add route to say
      # that one would move (TUNNEL-ROUTE-TAKEOVER). Only for that hint: the change's own run asks again. Nil when they
      # can't all be read.
      def tunneled(id)
        found = get("/zones/#{id}/dns_records?type=CNAME&proxied=true&per_page=1000")
        return unless found.ok? && found.json.dig("result_info", "total_pages").to_i <= 1

        Array(found.json["result"]).select { _1["proxied"] == true && Runs::TunnelTakeover::TARGET.match?(_1["content"].to_s) }.to_h { [ _1["name"], _1["content"] ] }.presence
      end

      # The two Access reads, in the account the allowed zones are in.
      def access_checks
        account = @accounts.values_at(*@settings["zones"]).compact.first
        return unless account # no zone of its own, or none naming its account: nothing to read (Cloudflare Access isn't offered)

        passed("The zones are in account #{account['name']}", "access_account" => account) # not "account": Tunnel's own result is that
        access = Integrations::CloudflareAccess.new(token: @credential, account_id: account["id"], beat: @beat)
        access_read(CloudflareAccess::APPS_PERMISSION) do
          domains = access.app_domains
          passed("Lists Access applications (#{CloudflareAccess::APPS_PERMISSION})", "access_apps" => { "domains" => domains.join(",") })
        end
        access_read(CloudflareAccess::IDP_PERMISSION, fallback: CloudflareAccess::IDP_FALLBACK) do
          found = access.otp_idp_id.present?
          passed("Lists identity providers (#{CloudflareAccess::IDP_PERMISSION}): #{found ? 'One-time PIN is set up' : 'no One-time PIN login method'}",
                 "access_login" => { "onetimepin" => found ? "yes" : "no" })
        end
      end

      def access_read(permission, fallback: nil)
        yield
      rescue CloudflareAccess::Refused => e
        what = permission.start_with?("Access: Apps") ? "Access applications" : "identity providers"
        return optional_failed("Optional: couldn't list #{what}: #{e.message}: test again") unless e.permission?

        optional_failed("Optional: can't list #{what} (#{e.message}): give the token #{permission}" \
                        "#{" (or, if Cloudflare refuses that for this list, #{fallback})" if fallback}, for Cloudflare Access")
      end

      # Account, Cloudflare Tunnel, Edit, which Terraform needs to create and destroy tunnels: the zones' account (one), from
      # the zones themselves, recorded with its result for the tunnels' generated files (the ID isn't secret), and its
      # tunnels listed. Listing proves the permission's read, which Edit includes; only creating a tunnel would prove Edit
      # itself, and a check creates nothing. Optional: a token without it still passes, for instances' DNS; only Cloudflare
      # Tunnel is refused (Integrations::Cloudflare.account_id).
      def tunnel_access(zone_ids)
        return if zone_ids.empty?

        zones = zone_ids.map { get("/zones/#{_1}") }
        accounts = zones.select(&:ok?).filter_map { _1.json.dig("result", "account", "id") }.uniq
        unanswered = zones.find { unanswered?(_1) } if accounts.empty?
        return not_listed(unanswered) if unanswered
        return optional_failed("#{NO_ONE_ACCOUNT}: Cloudflare Tunnel needs it") unless accounts.one? && accounts.first.to_s.match?(/\A\h{32}\z/)

        tunnels = get("/accounts/#{accounts.first}/cfd_tunnel?per_page=1&is_deleted=false")
        return passed("Lists Cloudflare Tunnels in the zones' account", "account" => { "id" => accounts.first }) if tunnels.ok?

        return not_listed(tunnels) if unanswered?(tunnels)

        optional_failed("#{NO_TUNNELS}: #{said(tunnels, 'errors', 0, 'message')}: give the token Account, Cloudflare Tunnel, Edit, for Cloudflare Tunnel")
      end

      def unanswered?(response) = !response.ok? && CloudflareAccess::REFUSED.exclude?(response.status)

      def not_listed(response) = optional_failed("#{NOT_LISTED}: #{said(response, 'errors', 0, 'message')}: test again")

      def visible_zones
        @accounts = {}
        (1..MAX_PAGES).each_with_object({}) do |page, zones|
          response = get("/zones?per_page=50&page=#{page}")
          stop("Couldn't list zones: #{said(response, 'errors', 0, 'message')}: give the token Zone Read") unless response.ok?
          response.json["result"].each do |zone|
            zones[zone["name"]] = zone["id"]
            account = zone["account"].to_h
            @accounts[zone["name"]] = { "id" => account["id"].to_s, "name" => account["name"].to_s } if CloudflareAccess::ACCOUNT.match?(account["id"].to_s)
          end
          break zones if page >= response.json.dig("result_info", "total_pages").to_i
        end
      end

      # As the data source asks: GET /zones?name=<zone> returns that zone.
      def found_by_name?(name, id)
        response = get("/zones?name=#{CGI.escape(name)}")
        response.ok? && Array(response.json["result"]).any? { _1["name"] == name && _1["id"] == id }
      end

      def get(path) = http.get("#{API}#{path}", headers: { "Authorization" => "Bearer #{@credential}" })
    end
  end
end
