module Integrations
  # Cloudflare Access's two reads (CLOUDFLARE-ACCESS-SERVICE, ADR 0025), with the Cloudflare integration's token, on the
  # worker only: the account's identity providers, for the One-time PIN login method's ID the worker passes to
  # Terraform (point 4), and its Access applications' hostnames, so a hostname with one made outside op-works is refused
  # (point 5). Neither writes anything. The integration's check uses both too (Checks::Cloudflare).
  class CloudflareAccess
    API = "https://api.cloudflare.com/client/v4".freeze
    ONE_TIME_PIN = "onetimepin".freeze
    # Where One-time PIN is added in Cloudflare's dashboard.
    LOGIN_METHODS = "Zero Trust › Integrations › Identity providers".freeze
    MAX_PAGES = 10
    APPS_PERMISSION = "Access: Apps and Policies › Edit".freeze
    IDP_PERMISSION = "Access: Identity Providers › Read".freeze
    # If Cloudflare refuses the granular read for the identity provider list, the token uses this (ADR 0025 point 3).
    IDP_FALLBACK = "Access: Organizations, Identity Providers, and Groups › Read".freeze
    ACCOUNT = /\A[0-9a-f]{32}\z/

    # What Cloudflare answers for want of a permission. Anything else (429, 503) says nothing of the token.
    REFUSED = [ 401, 403 ].freeze

    # A read that didn't give its list: the permission the token needs for it, and Cloudflare's own words.
    class Refused < StandardError
      attr_reader :permission

      def initialize(permission, message, status:)
        @permission = permission
        @status = status
        super(message)
      end

      # Whether it was for want of that permission.
      def permission? = REFUSED.include?(@status)
    end

    def initialize(token:, account_id:, beat: -> { })
      raise ArgumentError, "the account ID must be 32 hexadecimal characters" unless ACCOUNT.match?(account_id.to_s)

      @token = token
      @account_id = account_id
      @http = Http.new(beat:)
    end

    # The One-time PIN identity provider's ID, or nil when the account has none.
    def otp_idp_id
      list("identity_providers", IDP_PERMISSION).find { _1["type"] == ONE_TIME_PIN }&.fetch("id", nil)
    end

    # Whether an application's domain is the hostname, or a path of it, for which Cloudflare then asks only that application.
    def self.covers?(hostname, domain) = domain == hostname || domain.start_with?("#{hostname}/")

    # What the Access applications are for, as Cloudflare has them, lowercase: each hostname, with its path where it has one.
    def app_domains
      list("apps", APPS_PERMISSION).flat_map { names(_1) }.uniq
    end

    # Those of the hostnames that Cloudflare asks a sign-in for: by an application for just that name or, with none, for all names beside
    # it. Each such application must have a policy, and none that lets people by. What can't be read doesn't count.
    def asking(hostnames)
      apps = list("apps", APPS_PERMISSION).map { [ names(_1), _1["policies"] ] }
      hostnames.select do |hostname|
        own, wide = [ hostname, "*.#{hostname.split('.', 2).last}" ].map { |name| apps.filter_map { |names, policies| [ policies ] if names.include?(name) } }
        found = own.presence || wide
        found.any? && found.flatten(1).all? { |policies| policies.is_a?(Array) && policies.any? && policies.all? { _1.is_a?(Hash) && _1["decision"].present? && _1["decision"] != "bypass" } }
      end
    end

    private

    def names(app) = [ app["domain"], *app["self_hosted_domains"], *Array(app["destinations"]).grep(Hash).pluck("uri") ].map { _1.to_s.downcase }.compact_blank

    def list(what, permission)
      (1..MAX_PAGES).each_with_object([]) do |page, found|
        response = @http.get("#{API}/accounts/#{@account_id}/access/#{what}?per_page=50&page=#{page}", headers: { "Authorization" => "Bearer #{@token}" })
        unless response.ok?
          said = begin
            Said.short(response.json.dig("errors", 0, "message"), @token)
          rescue Http::Unreachable
            ""
          end
          raise Refused.new(permission, [ "HTTP #{response.status}", said.presence ].compact.join(": "), status: response.status)
        end

        found.concat(Array(response.json["result"]))
        break found if page >= response.json.dig("result_info", "total_pages").to_i
      end
    end
  end
end
