module Integrations
  module Checks
    # Cloudflare with an API token (NFR-1): it is active, reads DNS in each project's zone, and sees no other zone.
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

          records = get("/zones/#{id}/dns_records?per_page=1")
          records.ok? ? passed("Reads DNS in #{name}") : failed("Can't read DNS in #{name}: #{said(records, 'errors', 0, 'message')}")
        end
        extra = zones.keys - wanted
        extra.empty? ? passed("Sees no zone outside #{wanted.join(', ')}") : failed("Can also see #{extra.first(5).join(', ')}: limit the token to the projects' zones (NFR-1)")
      end

      def visible_zones
        (1..MAX_PAGES).each_with_object({}) do |page, zones|
          response = get("/zones?per_page=50&page=#{page}")
          stop("Couldn't list zones: #{said(response, 'errors', 0, 'message')}") unless response.ok?
          response.json["result"].each { zones[_1["name"]] = _1["id"] }
          break zones if page >= response.json.dig("result_info", "total_pages").to_i
        end
      end

      def get(path) = http.get("#{API}#{path}", headers: { "Authorization" => "Bearer #{@credential}" })
    end
  end
end
