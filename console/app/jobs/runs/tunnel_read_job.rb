module Runs
  # The Tunnel tab's read (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8; ADR 0003's amendment), read-only: ansible/tunnel_read.yml
  # on the instance for cloudflared's metrics and /ready on 127.0.0.1, its unit's state, the tunnel's ID and the
  # journal's last lines. The play prints none of it: it fetches one report into this run's workspace, which is redacted
  # here (query strings, authorization and cookie values, token-shaped strings) and kept as the instance's TunnelRead,
  # never written to the run's log. Every 5 minutes for each instance with the tunnel (TunnelReadsJob), and from Refresh.
  # Each route's DNS state isn't read here: it comes from the root's plans (TunnelRead.record_dns!).
  class TunnelReadJob < RunJob
    include AnsibleWork

    job_type "tunnel_read"
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    ANSIBLE_TIMEOUT = 5.minutes
    JOURNAL = 6
    METRIC = /\A(?<name>[a-z_]+)(?:\{(?<labels>[^}]*)\})? (?<value>[0-9.eE+-]+)\z/
    LABEL = /(?<key>[a-z_]+)="(?<value>[^"]*)"/
    LINE = /\A\S+ \S+ [^:]+: (?:\S+Z )?(?<level>DBG|INF|WRN|ERR|FTL) (?<text>.*)\z/
    UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
    VERSION = /\A\d{4}\.\d{1,2}\.\d{1,3}\z/
    RENAMED = /\A\d{4}-\d\d-\d\dT[\d:.]{15}Z\z/ # the last rename that the tunnel's record has taken in (Maintenance.renamed)
    ROUTES = 500 # more than any tunnel has: a longer list isn't kept
    ROUTE = %w[hostname vm port scheme].freeze
    LOCATION = /\A[a-z]{3}\d{2}\z/

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        report = workspace.join("tunnel-report.json")
        recap = playbook(log, workspace, host, { "OP_WORKS_TUNNEL_REPORT" => report.to_s }, check: false, file: "tunnel_read.yml")
        if recap&.unreachable&.positive?
          TunnelRead.record!(tenant:, name:, run:, state: "unreachable")
          @unreachable = true
          raise Runs::Failure.new("check_failed", "#{name} couldn't be reached.")
        end
        raise Runs::Failure.new("check_failed", "The tunnel read didn't finish#{": #{recap.failed} failed" if recap}.") unless recap&.finished?

        vm = parse(reported(report))
        state = status(vm)
        TunnelRead.record!(tenant:, name:, run:, state:, vm:)
        maintenance_read(tenant, name, vm["maintenance"])
        summary = "#{state.capitalize}: #{vm['connections'] || 0} of #{TunnelRead::CONNECTIONS} connections#{", cloudflared #{vm['version']}" if vm['version']}."
        run.update_columns(summary:)
        log.console(summary)
      end
    rescue Runs::Ended
      raise # cancelled or recovered: not a finding about the tunnel
    rescue StandardError # a failure, or an error RunJob ends the run on: the tab says the last read failed
      TunnelRead.record!(tenant: run.root, name: run.parameters.fetch("instance"), run:, state: "failed") unless @unreachable
      raise
    end

    # A journal line as the tab may show it (owner, 2026-12-17): query strings' values, authorization and cookie values,
    # and token-shaped strings replaced by [redacted]. An instance's own ID (a UUID) stays.
    def self.redact(text)
      text.to_s
          .gsub(/(?<=[?&])([^=\s&"'#]{1,64}=)[^&\s"'#]+/) { "#{Regexp.last_match(1)}[redacted]" }
          .gsub(/\b(authorization|proxy-authorization|cookie|set-cookie|cf-access-token|cf-access-client-secret|x-api-key|token|secret|password)(["']?\s*[:=]\s*["']?)(?:bearer\s+|basic\s+)?[^\s"',;&]+/i) { "#{Regexp.last_match(1)}#{Regexp.last_match(2)}[redacted]" }
          .gsub(/\beyJ[\w-]+\.[\w-]+\.[\w-]*/, "[redacted]")
          .gsub(/[A-Za-z0-9+\/_=-]{32,}/) { UUID.match?(_1) ? _1 : "[redacted]" }
    end

    private

    # What it found of maintenance settles what a switch left open (INSTANCE-MAINTENANCE), and open pages follow it.
    def maintenance_read(tenant, name, found)
      tunnel = Instance.current.find_by(tenant:, name:) or return
      Maintenance.read!(tunnel, found)
      Turbo::StreamsChannel.broadcast_refresh_later_to(:instances)
    end

    # The names, what they send (Maintenance.current_answers), and each thing that must hold (MaintenanceStatus), as the
    # instance's own script says them; nothing when it said nothing.
    def maintenance(report)
      given = report["maintenance"]
      return {} unless given.is_a?(Hash)

      holds = %w[matches loaded ready page].index_with { given[_1] == true }
      names = Array(given["names"]).grep(Generated::InstanceFile::NAME)
      answers = given["answers"].is_a?(Hash) ? given["answers"].slice(*names).select { _2.to_s.match?(/\A\h{64}\z/) } : {}
      { "maintenance" => { "file" => given["file"].to_s[/\A(?:there|none|unreadable)\z/], "names" => names, "answers" => answers, "wrong" => Array(given["wrong"]) & names, "renamed" => given["renamed"].to_s[RENAMED].to_s, "at" => Time.current.utc.iso8601(6), **holds } }
    end

    # The routes that are served, as the instance's record has them, or nothing when it has none (TunnelRead.record! then keeps the last).
    def live(report)
      given = report["live"].to_h
      return {} unless given["routes"].is_a?(Array) && given["routes"].size <= ROUTES

      routes = given["routes"].grep(Hash).map { _1.slice(*ROUTE) }.select { ServiceCatalog::HOSTNAME.match?(_1["hostname"].to_s) && Generated::InstanceFile::NAME.match?(_1["vm"].to_s) && _1["port"].is_a?(Integer) && ServiceCatalog::SCHEMES.include?(_1["scheme"]) }
      { "live" => { "routes" => routes, "unchecked" => Array(given["unchecked"]) & routes.pluck("hostname"), "renamed" => given["renamed"].to_s[RENAMED].to_s, "at" => Time.current.utc.iso8601(6) } }
    end

    def reported(file)
      raise Runs::Failure.new("error", "The play fetched no report.") unless file.file?

      report = JSON.parse(file.read)
      file.delete
      raise Runs::Failure.new("error", "The play's report isn't the shape tunnel_read.yml writes.") unless report.is_a?(Hash) && report["unit"].is_a?(String) && report["metrics"].is_a?(Array)

      report
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape tunnel_read.yml writes.")
    end

    # The report as the tab reads it: only the fields it shows, each checked, the journal redacted.
    def parse(report)
      unit = report["unit"].lines.to_h { _1.chomp.split("=", 2) }.compact
      metrics = Array(report["metrics"]).filter_map { METRIC.match(_1.to_s.strip) }
      value = ->(name) { metrics.find { _1[:name] == name }&.then { |m| m[:value].to_f.to_i } }
      labels = ->(m) { m[:labels].to_s.scan(LABEL).to_h }
      journal = Array(report["journal"]).last(JOURNAL).map { journal_line(_1.to_s) }
      { "active_state" => unit["ActiveState"].to_s.first(16).presence, "sub_state" => unit["SubState"].to_s.first(16).presence, "load_state" => unit["LoadState"].to_s.first(16).presence,
        "active_since" => unit["ActiveEnterTimestamp"].to_s[/\A@(\d+)\z/, 1]&.then { Time.zone.at(_1.to_i).utc.iso8601 },
        "ready" => report["ready"] == 200, "connections" => value.("cloudflared_tunnel_ha_connections"),
        "requests" => value.("cloudflared_tunnel_total_requests"), "errors" => value.("cloudflared_tunnel_request_errors"),
        "locations" => metrics.select { _1[:name] == "cloudflared_tunnel_server_locations" && _1[:value].to_f.positive? }.filter_map { labels.(_1)["edge_location"] }.grep(LOCATION).uniq.sort.first(8),
        "version" => metrics.find { _1[:name] == "build_info" }&.then { labels.(_1)["version"] }.to_s[VERSION],
        "tunnel_id" => Array(report["tunnel"]).first.to_s.delete_prefix("tunnel: ").strip[UUID],
        "protocol" => Array(report["journal"]).reverse.map(&:to_s).find { _1.include?("protocol=") }.to_s[/protocol=(quic|http2)\b/, 1],
        "journal" => journal, **maintenance(report), **live(report) }
    end

    def journal_line(line)
      match = LINE.match(line.strip)
      time = line[/\A\S*T(\d\d:\d\d:\d\d)/, 1]
      { "time" => time, "level" => match&.[](:level), "text" => self.class.redact(match ? match[:text] : line).first(300) }
    end

    def status(vm)
      return "offline" unless vm["active_state"] == "active" && vm["connections"].to_i.positive?

      vm["connections"] >= TunnelRead::CONNECTIONS ? "online" : "degraded"
    end
  end
end
