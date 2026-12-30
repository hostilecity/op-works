module Integrations
  # The worker's client for Fleet Security's operator API (ADR 0015; Fleet Security's ADR 0033 and docs/api/operator): pre-register
  # a requested VM's host, issue a new token for a pending host the console pre-registered, find hosts by hostname, and
  # retire one. Only on the worker, with the Fleet Security integration's service credential (ADR 0003). Bodies are never
  # logged: a token comes back once, to the caller, and an error becomes Refused with Fleet Security's code.
  #
  # A 503 overloaded or 429 rate_limited is tried once more after its Retry-After, when that is short (MAX_WAIT);
  # otherwise Refused says when to try again.
  class FleetCmdb
    BASE = "/api/operator/v1".freeze
    MAX_WAIT = 15 # seconds
    BUSY = %w[overloaded rate_limited].freeze

    # Fleet Security answered with an error. code: its error code ("host_exists", "not_found", ...); host_id: the existing
    # host's id, for 409 host_exists; retry_after: seconds, for 503 and 429.
    class Refused < StandardError
      attr_reader :status, :code, :host_id, :retry_after

      def initialize(status:, code:, host_id: nil, retry_after: nil)
        @status = status
        @code = code
        @host_id = host_id
        @retry_after = retry_after
        super("Fleet Security answered HTTP #{status}#{" (#{code})" if code}")
      end
    end

    # liveness: online, stale or offline for an active host; nil otherwise, and before its first heartbeat. last_seen_at:
    # its agent's last heartbeat, or nil.
    Host = Data.define(:id, :hostname, :enrollment_state, :managed, :liveness, :last_seen_at) do
      def initialize(liveness: nil, last_seen_at: nil, **rest) = super
    end
    Issued = Data.define(:host, :token, :expires_at)

    UNGUARDED = "Fleet Security's public dashboard address isn't saved in Settings, Integrations, so the console can't refuse Fleet Security's public name: " \
                "add it before the console pre-registers or retires hosts".freeze

    # Whether the console may write to Fleet Security: the integration is set up, which needs its public dashboard address
    # (a required field), so the public-name guard can work.
    def self.ready? = Integration.for("fleet_cmdb").set_up?

    # Fleet Security's public dashboard address, for links (InstancesHelper), or nil while it isn't saved.
    def self.dashboard_url = Integration.for("fleet_cmdb").settings.to_h["dashboard_url"].presence

    # settings: the integration's (url, dashboard_url, certificate_sha256). wait: sleeps that many seconds (a stand-in in
    # specs).
    def initialize(settings:, credential:, beat: -> { }, wait: ->(seconds) { sleep(seconds) })
      @url = settings.fetch("url")
      # Checked when saved too; again here, for settings saved before that check (review R107-S4).
      raise Runs::Failure.new("refused", UNGUARDED) unless Catalog.public_dashboard_host(settings)
      raise Runs::Failure.new("refused", "Fleet Security's API address is its public dashboard name: save its private agent hostname in Settings, Integrations") if Catalog.public_dashboard?(@url, settings["dashboard_url"])

      @credential = credential
      @beat = beat
      @wait = wait
      @http = Http.new(pin: settings["certificate_sha256"], pinnable: true, beat:)
    end

    # POST /hosts: a pending host and its one-time token (scope hosts:preregister).
    def preregister(name:, hostname:, description:) = issued(call(:post, "/hosts", { name:, hostname:, description: }, expect: 201))

    # POST /hosts/:id/enrollment_token: a new token for the console's own pending host that has never enrolled; earlier
    # unused tokens for it stop working (scope hosts:preregister).
    def enrollment_token(id) = issued(call(:post, "/hosts/#{Integer(id)}/enrollment_token", {}, expect: 201))

    # POST /hosts/:id/reenroll: a token that re-enrolls the console's own active host on a new machine, its agent's old
    # credential refused once the token is redeemed (scope hosts:reenroll, high risk: ADR 0015 as amended; owner,
    # 2026-12-21). Only a rebuilt instance's services install asks for one (Runs::FleetEnrollment).
    def reenroll(id) = issued(call(:post, "/hosts/#{Integer(id)}/reenroll", {}, expect: 201))

    # GET /hosts?hostname=: the hosts that are not retired with exactly this hostname (scope hosts:read). One page of 50
    # is plenty: Fleet Security lets the API pre-register one host per hostname, and the dashboard rarely makes more.
    def hosts(hostname)
      json = call(:get, "/hosts?#{{ hostname: }.to_query}", nil, expect: 200)
      Array(json["hosts"]).map { host(_1) }
    end

    # GET /hosts/:id: one host, retired included, with where its enrollment stands and whether it reports (scope
    # hosts:read). The services apply reads the instance's stored host before it asks for a token (FLEET-AGENT-SERVICE).
    def read_host(id) = host(call(:get, "/hosts/#{Integer(id)}", nil, expect: 200).fetch("host"))

    # POST /hosts/:id/retire: retires the console's own host, which revokes its agent credential (scope hosts:retire).
    # The hostname must be the host's, as the dashboard asks an operator to type it.
    def retire(id, hostname:) = host(call(:post, "/hosts/#{Integer(id)}/retire", { hostname: }, expect: 200).fetch("host"))

    private

    def call(method, path, body, expect:, retried: false)
      headers = { "Authorization" => "Bearer #{@credential}" }
      response = if method == :get
        @http.get("#{@url}#{BASE}#{path}", headers:)
      else
        @http.post("#{@url}#{BASE}#{path}", body: body.to_json, headers: headers.merge("Content-Type" => "application/json"))
      end
      return response.json if response.status == expect

      refused = refusal(response)
      raise refused unless !retried && BUSY.include?(refused.code) && refused.retry_after.to_i.between?(1, MAX_WAIT)

      @wait.(refused.retry_after)
      @beat.call
      call(method, path, body, expect:, retried: true)
    end

    def refusal(response)
      error = begin
        response.json["error"]
      rescue Http::Unreachable
        nil
      end
      error = {} unless error.is_a?(Hash)
      code = error["code"].to_s[/\A[a-z_]{1,64}\z/]
      host_id = error["host_id"].is_a?(Integer) ? error["host_id"] : nil
      retry_after = response.header("Retry-After").to_s[/\A\d{1,5}\z/]&.to_i
      Refused.new(status: response.status, code:, host_id:, retry_after:)
    end

    def issued(json)
      token = json.dig("enrollment_token", "token").to_s
      raise Http::Unreachable, "Fleet Security's answer had no enrollment token" unless token.match?(/\A[A-Za-z0-9_-]{32,128}\z/)

      Issued.new(host: host(json.fetch("host")), token:, expires_at: Time.iso8601(json.dig("enrollment_token", "expires_at").to_s))
    rescue KeyError, ArgumentError, TypeError, NoMethodError
      raise Http::Unreachable, "Fleet Security's answer wasn't a host with a token"
    end

    def host(json)
      liveness = json["liveness"].to_s[/\A[a-z_]{1,16}\z/]
      seen = json["last_seen_at"].is_a?(String) ? Time.iso8601(json["last_seen_at"]) : nil
      Host.new(id: Integer(json.fetch("id")), hostname: json.fetch("hostname").to_s, enrollment_state: json.fetch("enrollment_state").to_s,
               managed: json.fetch("managed") == true, liveness:, last_seen_at: seen)
    rescue KeyError, ArgumentError, TypeError, NoMethodError
      raise Http::Unreachable, "Fleet Security's answer wasn't a host"
    end
  end
end
