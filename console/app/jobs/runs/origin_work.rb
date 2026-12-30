module Runs
  # Whether cloudflared would take the certificate of the app that a new or changed route goes to (TUNNEL-ORIGIN-CERT, FR-6.8). It
  # checks the public hostname against it, and answers 502 for one that doesn't fit, so a hostname moved to such a route goes down.
  #
  # The tunnel's instance looks (ansible/tunnel_origins.yml), from where cloudflared does and by its rules, at https routes that are new
  # or changed there alone. It is asked three times:
  #
  # - In the change's check. A certificate that doesn't fit refuses it. An app that doesn't answer doesn't, as the rule to it may not be
  #   there yet: the check says that it will be looked at again.
  # - Before the merge: then neither goes on, but for an app that doesn't answer while the change has rules still to add.
  # - After those rules, before any DNS record moves or cloudflared's configuration changes. The role looks once more itself, just before it writes.
  #
  # A route that isn't the change's own can be in trouble too: one whose change stopped after its merge and was rejected is still on main,
  # and a play would serve it. So it stops the change as well, and he is told that he can remove it. A change that only removes routes is
  # never stopped, or two such routes would keep each other there: the role holds back what cloudflared wouldn't take, and does the rest.
  # So it does for any change on a rebuilt instance, where stopping would leave every hostname of the tunnel down.
  #
  # The report has a word for each route and nothing of what the app sent. The sentences are made here, from the names the worker gave.
  module OriginWork
    ORIGINS = "OP_WORKS_ORIGINS ".freeze
    # What may be so only for now, or only from here.
    PASSING = %w[silent unknown].freeze
    # How often an app that doesn't answer is asked once the change's rules are there: OPNsense may take a while to know a new alias's name.
    TRIES_AFTER_RULES = 12
    HOLD = { "cloudflare_tunnel_hold" => true }.freeze

    # had: its hostname has a route that stays when this one is held back. rebuilt: the instance has no record of its routes, so the
    # role holds back there, but for an app that doesn't answer.
    Problem = Data.define(:hostname, :vm, :port, :word, :had, :rebuilt) do
      def initialize(had: false, rebuilt: false, **rest) = super

      def held? = !(rebuilt && passing?)

      def passing? = PASSING.include?(word)

      def words
        case word
        when "name" then "#{vm}'s certificate doesn't cover #{hostname}. Add that name to it, then try again."
        when "expired" then "#{vm}'s certificate for #{hostname} has expired. Renew it, then try again."
        when "early" then "#{vm}'s certificate for #{hostname} isn't valid yet. Replace it, then try again."
        when "untrusted" then "#{vm}'s certificate for #{hostname} isn't one that Cloudflare Tunnel trusts. Use a public one or Cloudflare's Origin CA, with its whole chain, then try again."
        when "not_tls" then "#{vm} doesn't use HTTPS on port #{port}. Set #{hostname}'s origin to HTTP, or turn on HTTPS there, then try again."
        when "refused" then "#{vm} refuses a secure connection for #{hostname}. Check that it has a certificate for that name, then try again."
        when "silent" then "#{vm} doesn't answer on port #{port}. Check that its app is running and that the port is open to the tunnel, then try again."
        else "#{vm}'s certificate for #{hostname} couldn't be checked. Read the log, then try again."
        end
      end

      # Of one that the role held back on tunnel: what its visitors get, why, and what brings it.
      def words_held(tunnel)
        now = had ? "#{hostname}'s new route was held back, so it still goes where it did." : "#{hostname} was held back, so it has no route yet."
        "#{now} #{words.sub(', then try again.', ", then use Check and approve on #{tunnel}'s Services tab.")}"
      end

      # Of a route that the change isn't about: both ways out of it.
      def words_of_another = "Another route on this tunnel, #{hostname}, isn't ready. #{words_or_remove}"

      def words_or_remove = words.sub(", then try again.", ", or remove that route, then try again.")
    end

    private

    # The problems the instance found, none when no route is new, or nil when it didn't say. content: the services file whose routes it is to have.
    def origin_problems(change, log, workspace, host, content, **told)
      routes = https_routes(content)
      return [] if routes.empty?

      after = @run.log_lines.maximum(:position) || 0
      playbook(log, workspace, host, {}, check: true, file: "tunnel_origins.yml", extra_vars: Maintenance.playbook_vars(routes.map { _1["vm"] }).merge(new_tunnel(change), routes_read(change.root, change.instance_name, routes_in(YAML.safe_load(content))), told.stringify_keys))
      reported_origins(@run, routes, after:)
    end

    # What the role and tunnel_origins.yml are told of a tunnel that this change installs: with no record there, its routes would pass for a rebuilt instance's.
    def new_tunnel(change) = change.tunnel_values&.fetch("install", false) == true ? { "cloudflare_tunnel_new" => true } : {}

    def role_told(change, content) = new_tunnel(change).merge(routes_read(change.root, change.instance_name, routes_in(YAML.safe_load(content.to_s))), only_removes_routes?(change, content) ? HOLD : {})

    # What the last read found served there, for an instance that has no record of it, as after a rebuild; none when that isn't known.
    # The instance said it, and whoever had it could have made it say anything: so only main's hostnames count, and only where main, or
    # a merged change, has led that hostname to the same instance, port and scheme.
    def routes_read(tenant, name, routes)
      names = InstanceNames.new
      live = TunnelRead.find_by(tenant:, name:)&.live(names) or return {}

      { "cloudflare_tunnel_before" => live.select { |one| !one["unchecked"] && routes.any? { _1["hostname"] == one["hostname"] } && (routes.include?(one) || once_on_main?(one, names)) } }
    end

    def once_on_main?(route, names)
      led = route.slice("hostname", "port", "scheme")
      merged = ChangeRequest.where.not(merge_sha: nil).where("files @> ?", [ { services: { services: { ServiceCatalog::TUNNEL => { routes: [ led ] } } } } ].to_json)
      merged.any? do |change|
        routes = change.files.filter_map { _1["services"] }.flat_map { routes_in(_1["services"]) }
        routes.any? { _1.slice(*led.keys) == led && names.current(_1["vm"], since: change.merged_at || change.created_at) == route["vm"] }
      end
    end

    # Only routes that were asked about, and only words known here.
    def reported_origins(run, routes, after: 0)
      message = play_messages(run, ORIGINS, after:).last or return
      report = JSON.parse(message.delete_prefix(ORIGINS))
      report.fetch("problems").map do |found|
        route = routes.find { _1["hostname"] == found["hostname"] } or return
        Problem.new(hostname: route["hostname"], vm: route["vm"], port: route["port"], word: found["problem"], had: found["had"] == true, rebuilt: report["rebuilt"] == true)
      end
    rescue JSON::ParserError, KeyError, NoMethodError, TypeError
      nil
    end

    def https_routes(content) = routes_in(YAML.safe_load(content.to_s)).select { _1["scheme"] == "https" }

    def routes_in(services) = services.is_a?(Hash) ? Array(services.dig(ServiceCatalog::TUNNEL, "routes")).grep(Hash) : []

    # Main's routes before the change, or nil when that isn't known: from its file, as the change is written (@main_before), and then
    # from what that check kept with the change's routes, or in its summary. Check and approve's change has none of its own.
    def routes_before(change, content)
      return routes_in(YAML.safe_load(content.to_s)) if change.checks_main?
      return routes_in(YAML.safe_load(@main_before)) if @main_before

      change.tunnel_values.to_h["routes_before"] || change.plan_summary.to_h["services_before"]&.then { routes_in(_1) }
    rescue Psych::Exception
      nil
    end

    def only_removes_routes?(change, content)
      before, now = routes_before(change, content), routes_in(YAML.safe_load(content.to_s))
      before.present? && (now - before).empty? && (before - now).any?
    end

    # The change's own first. When it isn't known which those are, each with both ways out.
    def origin_words(change, content, problems)
      before = routes_before(change, content) or return problems.first(3).map(&:words_or_remove).join(" ")
      others = before & https_routes(content)
      problems.partition { |problem| others.none? { _1["hostname"] == problem.hostname } }.then { |own, rest| [ *own.map(&:words), *rest.map(&:words_of_another) ] }.first(3).join(" ")
    end

    # Those that stop the change. On a rebuilt instance only its own do, as far as they are known: the role holds the others back.
    def stopping(change, content, problems)
      before = routes_before(change, content)
      problems.reject { |problem| problem.rebuilt && (before.nil? || (before & https_routes(content)).any? { _1["hostname"] == problem.hostname }) }
    end

    # In the change's check. Returns what its summary adds, or nil. An instance that can't be reached is the check's own to say.
    def check_origins!(change, log, workspace, host, content)
      return if only_removes_routes?(change, content)

      found = origin_problems(change, log, workspace, host, content).to_a
      problems = stopping(change, content, found)
      wrong = problems.reject(&:passing?)
      raise Runs::Failure.new("refused", "#{origin_words(change, content, wrong)} Nothing was changed", plan_again: true) if wrong.any?
      held = (found - problems).select(&:held?)
      return "#{origin_words(change, content, held)} #{held.one? ? 'It' : 'They'} will be held back." if held.any?
      return if problems.empty?

      apps = problems.map(&:vm).uniq
      "#{apps.map { "#{_1}'s" }.to_sentence} certificate#{'s' if apps.many?} couldn't be read yet: #{apps.one? ? 'it is' : 'they are'} checked again before anything moves."
    end

    # Before the merge, on main as it is now with the change's services file in it.
    def recheck_origins_unmerged!(change, run, log)
      return if change.merged? || change.checks_main? || change.moves_data?

      content = change.file_operations.filter_map { |operation, file| file.content if operation == :write && file.path == change.target_path }.first
      return if https_routes(content).empty? || only_removes_routes?(change, content)

      before_merge(change, run, log) do |workspace|
        file = workspace.join("repo", change.target_path)
        FileUtils.mkdir_p(file.dirname)
        file.write(content)
        problems = origin_problems(change, log, workspace, ansible_host(log, workspace, change.root, change.instance_name), content)
        refuse_unmerged!(change, "#{unlooked(change)} Nothing was merged") if problems.nil?
        problems = stopping(change, content, problems)
        problems = problems.reject(&:passing?) if change.opens_reach?
        refuse_unmerged!(change, "#{origin_words(change, content, problems)} Nothing was merged") if problems.any?
      end
    end

    # Once the change's rules are there, and before a record moves or cloudflared is given the routes.
    def recheck_origins!(change, log, workspace, host, content)
      return if only_removes_routes?(change, content)

      problems = origin_problems(change, log, workspace, host, content, **(change.reach_opened? ? { cloudflare_tunnel_tries: TRIES_AFTER_RULES } : {}))
      why = problems.nil? ? unlooked(change) : origin_words(change, content, stopping(change, content, problems))
      raise Runs::Failure.new("refused", "#{why} No route or DNS record was changed") if why.present?
    end

    # Whatever the role held back in its last play, for the change's page.
    def note_held!(change, tunnel, routes, log, after:)
      problems = reported_origins(@run, routes, after:).to_a.select(&:held?)
      return if problems.empty?

      problems.each { log.console(_1.words_held(tunnel)) }
      change.held_back!(problems.to_h { [ _1.hostname, _1.words_held(tunnel) ] })
    end

    def unlooked(change)
      return Runs::Reach.words(@reach_problem, change.instance_name) if @reach_problem

      "Whether the certificates of #{change.instance_name}'s new routes are right couldn't be checked. Read the log, then try again."
    end

    # The role's own look, just before it writes: its words in place of Ansible's recap.
    def refuse_reported_origins!(change, run, content, after:)
      return if only_removes_routes?(change, content) # they stopped nothing

      problems = reported_origins(run, https_routes(content), after:).to_a.reject(&:rebuilt) # nor did those on a rebuilt instance
      raise Runs::Failure.new("refused", "#{origin_words(change, content, problems)} The tunnel's routes are as they were") if problems.present?
    end
  end
end
