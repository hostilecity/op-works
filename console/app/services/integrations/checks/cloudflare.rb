module Integrations
  module Checks
    # Cloudflare with an API token (NFR-1): it is active, looks each allowed zone up by name (Zone Read, which modules/vm's
    # cloudflare_zone data source needs: VM-DNS-ZONE), reads DNS in it, and sees no other zone. Each zone it reads DNS in
    # is recorded with its result, name and ID, for Request VM to offer (Integrations::Cloudflare).
    #
    # Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, ADR 0025 point 3): apart from the rest, so a token without the Access
    # permissions still passes for DNS and Request instance keeps its zones; only Cloudflare Access is refused (its
    # install dialog names the permission). In the zones' account, it lists Access applications
    # (Access: Apps and Policies) and identity providers (Access: Identity Providers Read), writing nothing. It records the
    # account, the applications' hostnames (for the Protect dialog to refuse one made outside op-works) and whether there
    # is a One-time PIN login method, for the install dialog. Listing can't tell Read from Edit without writing, so Apps
    # and Policies Edit is proven by the first apply.
    class Cloudflare < Check
      API = "https://api.cloudflare.com/client/v4".freeze
      MAX_PAGES = 5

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

          records = get("/zones/#{id}/dns_records?per_page=1")
          records.ok? ? passed("Reads DNS in #{name}", "zone" => { "name" => name, "id" => id }) : failed("Can't read DNS in #{name}: #{said(records, 'errors', 0, 'message')}")
        end
        extra = zones.keys - wanted
        extra.empty? ? passed("Sees no zone outside #{wanted.join(', ')}") : failed("Can also see #{extra.first(5).join(', ')}: limit the token to the instances' zones (NFR-1)")
        access_checks
      end

      # The two Access reads, in the account the allowed zones are in.
      def access_checks
        account = @accounts.values_at(*@settings["zones"]).compact.first
        return failed_apart("Can't tell the Cloudflare account for Cloudflare Access: none of the zones was found") unless account

        passed("The zones are in account #{account['name']}", "account" => account)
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
        failed_apart("Can't list #{permission.start_with?('Access: Apps') ? 'Access applications' : 'identity providers'} (#{e.message}): give the token #{permission}" \
               "#{" (or, if Cloudflare refuses that for this list, #{fallback})" if fallback}")
      end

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
