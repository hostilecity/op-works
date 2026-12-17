module Integrations
  module Checks
    # Cloudflare with an API token (NFR-1): it is active, looks each allowed zone up by name (Zone Read, which modules/vm's
    # cloudflare_zone data source needs: VM-DNS-ZONE), reads DNS in it, and sees no other zone. Each zone it reads DNS in
    # is recorded with its result, name and ID, for Request VM to offer (Integrations::Cloudflare). Cloudflare Tunnel
    # (CLOUDFLARE-TUNNEL-SERVICE, ADR 0003's amendment): the zones' one account is recorded, and its tunnels listed.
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
        tunnel_access(wanted.filter_map { zones[_1] })
      end

      # Account, Cloudflare Tunnel, Edit, which Terraform needs to create and destroy tunnels: the zones' account (one), from
      # the zones themselves, recorded with its result for the tunnels' generated files (the ID isn't secret), and its
      # tunnels listed. Listing proves the permission's read, which Edit includes; only creating a tunnel would prove Edit
      # itself, and a check creates nothing. Optional: a token without it still passes, for instances' DNS; only Cloudflare
      # Tunnel is refused (Integrations::Cloudflare.account_id).
      def tunnel_access(zone_ids)
        return if zone_ids.empty?

        accounts = zone_ids.filter_map { get("/zones/#{_1}").then { |zone| zone.json.dig("result", "account", "id") if zone.ok? } }.uniq
        return optional_failed("Optional: can't tell which one account the zones are in: Cloudflare Tunnel needs it") unless accounts.one? && accounts.first.to_s.match?(/\A\h{32}\z/)

        tunnels = get("/accounts/#{accounts.first}/cfd_tunnel?per_page=1&is_deleted=false")
        return passed("Lists Cloudflare Tunnels in the zones' account", "account" => { "id" => accounts.first }) if tunnels.ok?

        optional_failed("Optional: can't list Cloudflare Tunnels in the zones' account: #{said(tunnels, 'errors', 0, 'message')}: give the token Account, Cloudflare Tunnel, Edit, for Cloudflare Tunnel")
      end

      def visible_zones
        (1..MAX_PAGES).each_with_object({}) do |page, zones|
          response = get("/zones?per_page=50&page=#{page}")
          stop("Couldn't list zones: #{said(response, 'errors', 0, 'message')}: give the token Zone Read") unless response.ok?
          response.json["result"].each { zones[_1["name"]] = _1["id"] }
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
