module Generated
  # One instance's Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, ADR 0025, FR-6.9): tf-config/tenants/<tenant>/
  # access_control_<name>.tf, a call of modules/access_control with its protected hostnames, each one's allow list (by
  # name only: the addresses are the console's, passed at plan and apply as a sensitive variable), session and bypass
  # paths. With the generated header (FR-2.4), written so terraform fmt leaves it as it is. Only in a new tenant's root,
  # whose generated variables.tf declares the three variables it reads (TenantRoot, access: true).
  #
  # hostnames: [{ "hostname" => ..., "allow" => list name, "session" => a SESSIONS key, "bypass" => [paths] }], in the
  # order they were protected.
  class AccessControlFile
    PATH = %r{\A(?<root>tf-config/tenants/[a-z][a-z0-9-]{0,23})/access_control_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.tf\z}
    NAME = InstanceFile::NAME
    HOST = AccessFile::HOST
    # Sessions as the provider takes them (a Go duration), and as the console says them.
    SESSIONS = { "30m" => "30 minutes", "6h" => "6 hours", "24h" => "24 hours", "168h" => "7 days", "720h" => "30 days" }.freeze
    DEFAULT_SESSION = "24h".freeze
    # A path from /, of the characters a URL path takes; * matches the rest. The whole site is never one (ADR 0025).
    BYPASS = %r{\A/[A-Za-z0-9._~!$&'()*+,;=:@%/-]{0,199}\z}
    # The whole site: /, /*, * and any path made only of / and *.
    WHOLE_SITE = %r{\A[/*]+\z}

    attr_reader :tenant, :name, :hostnames

    def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/access_control_#{name}.tf"

    # Why a bypass path can't be one, or nil.
    def self.bypass_refusal(path)
      return "This would open the whole site. To do that, remove protection instead." if WHOLE_SITE.match?(path.to_s)

      "A path starts with / and has no spaces or quotes." unless BYPASS.match?(path.to_s)
    end

    ROW = /^\s*\{ hostname = (".*?"), allow = (".*?"), session = (".*?"), bypass = \[(.*)\] \},$/

    # The hostnames that such a file has, as they were given to it; nil without a file. One that was written by hand in another form is
    # there by its name alone, so that no reader takes it for unprotected.
    def self.read(text)
      return if text.nil?

      rows = text.scan(ROW).to_h { |host, allow, session, bypass| [ JSON.parse(host), { "hostname" => JSON.parse(host), "allow" => JSON.parse(allow), "session" => JSON.parse(session), "bypass" => JSON.parse("[#{bypass}]") } ] }
      text.gsub(/^\s*#.*/, "").scan(/\bhostname"?\s*[=:]\s*"([^"]+)"/).flatten.uniq.map { rows.fetch(_1, { "hostname" => _1 }) }
    end

    # moved_from: the instance's name before a rename (INSTANCE-RENAME, Moved).
    def initialize(tenant:, name:, hostnames:, moved_from: nil)
      raise ArgumentError, "Cloudflare Access is only in a new tenant's root" unless Tenants::Roots::NAME.match?(tenant.to_s)
      raise ArgumentError, "name must be a lowercase DNS label" unless NAME.match?(name.to_s)

      raise ArgumentError, "moved_from must be another instance's name" unless moved_from.nil? || (NAME.match?(moved_from.to_s) && moved_from != name)

      @tenant = tenant
      @name = name
      @moved_from = moved_from
      @hostnames = check(hostnames)
    end

    def path = self.class.path_for(tenant, name)

    def declarations = [ [ "module", "access_control_#{name}" ] ]

    def content = Header.wrap(body)

    def body
      rows = hostnames.map do |h|
        "    { hostname = #{h['hostname'].to_json}, allow = #{h['allow'].to_json}, session = #{h['session'].to_json}, bypass = [#{h['bypass'].map(&:to_json).join(', ')}] },"
      end
      list = rows.empty? ? "  hostnames   = []" : "  hostnames = [\n#{rows.join("\n")}\n  ]"
      <<~HCL + (@moved_from ? Moved.block("access_control_#{@moved_from}", "access_control_#{name}") : "")
        # Cloudflare Access for #{name}'s hostnames (CLOUDFLARE-ACCESS-SERVICE, ADR 0025). Allow lists are named here: their
        # addresses are kept in the console and passed at plan and apply as a sensitive variable, never in git.
        module #{"access_control_#{name}".to_json} {
          source      = "../../modules/access_control"
          account_id  = var.cloudflare_account_id
          otp_idp_id  = var.access_otp_idp_id
          allow_lists = var.access_allow_lists
        #{list}
        }
      HCL
    end

    private

    def check(hostnames)
      raise ArgumentError, "hostnames must be a list" unless hostnames.is_a?(Array)

      hostnames.map do |h|
        raise ArgumentError, "each hostname must be a mapping" unless h.is_a?(Hash)

        h = h.stringify_keys.slice("hostname", "allow", "session", "bypass")
        raise ArgumentError, "#{h['hostname'].to_s.first(64).inspect} isn't a lowercase DNS name" unless HOST.match?(h["hostname"].to_s)
        raise ArgumentError, "#{h['allow'].to_s.first(64).inspect} isn't an allow list's name" unless AccessAllowList::NAME.match?(h["allow"].to_s)
        raise ArgumentError, "session must be one of #{SESSIONS.keys.join(', ')}" unless SESSIONS.key?(h["session"])
        raise ArgumentError, "bypass must be a list of paths" unless h["bypass"].is_a?(Array)

        h["bypass"].each { |path| raise ArgumentError, "bypass #{path.to_s.first(64).inspect}: #{self.class.bypass_refusal(path)}" if !path.is_a?(String) || self.class.bypass_refusal(path) }
        raise ArgumentError, "a hostname has a bypass path twice" if h["bypass"].uniq.size != h["bypass"].size

        h
      end.tap { |list| raise ArgumentError, "a hostname is listed twice" if list.map { _1["hostname"] }.uniq.size != list.size }
    end
  end
end
