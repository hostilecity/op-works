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
  # The report has a word for each route and nothing of what the app sent. The sentences are made here, from the names the worker gave.
  module OriginWork
    ORIGINS = "OP_WORKS_ORIGINS ".freeze
    # What may be so only for now, or only from here.
    PASSING = %w[silent unknown].freeze

    Problem = Data.define(:hostname, :vm, :port, :word) do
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
    end

    private

    # The problems the instance found, none when no route is new, or nil when it didn't say. content: the services file whose routes it is to have.
    def origin_problems(change, log, workspace, host, content)
      routes = https_routes(content)
      return [] if routes.empty?

      after = @run.log_lines.maximum(:position) || 0
      playbook(log, workspace, host, {}, check: true, file: "tunnel_origins.yml", extra_vars: Maintenance.playbook_vars(routes.map { _1["vm"] }).merge(new_tunnel(change).to_h))
      reported_origins(@run, routes, after:)
    end

    # What the role and tunnel_origins.yml are told of a tunnel that this change installs: with no record there, its routes would pass for a rebuilt instance's.
    def new_tunnel(change) = ({ "cloudflare_tunnel_new" => true } if change.tunnel_values&.fetch("install", false) == true)

    # Only routes that were asked about, and only words known here.
    def reported_origins(run, routes, after: 0)
      message = play_messages(run, ORIGINS, after:).last or return
      JSON.parse(message.delete_prefix(ORIGINS)).fetch("problems").map do |found|
        route = routes.find { _1["hostname"] == found["hostname"] } or return
        Problem.new(hostname: route["hostname"], vm: route["vm"], port: route["port"], word: found["problem"])
      end
    rescue JSON::ParserError, KeyError, NoMethodError, TypeError
      nil
    end

    def https_routes(content)
      services = YAML.safe_load(content.to_s)
      routes = services.is_a?(Hash) ? Array(services.dig(ServiceCatalog::TUNNEL, "routes")) : []
      routes.select { _1.is_a?(Hash) && _1["scheme"] == "https" }
    end

    def origin_words(problems) = problems.first(3).map(&:words).join(" ")

    # In the change's check. Returns what its summary adds, or nil. An instance that can't be reached is the check's own to say.
    def check_origins!(change, log, workspace, host, content)
      problems = origin_problems(change, log, workspace, host, content).to_a
      wrong = problems.reject(&:passing?)
      raise Runs::Failure.new("refused", "#{origin_words(wrong)} Nothing was changed", plan_again: true) if wrong.any?
      return if problems.empty?

      apps = problems.map(&:vm).uniq
      "#{apps.map { "#{_1}'s" }.to_sentence} certificate#{'s' if apps.many?} couldn't be read yet: #{apps.one? ? 'it is' : 'they are'} checked again before anything moves."
    end

    # Before the merge, on main as it is now with the change's services file in it.
    def recheck_origins_unmerged!(change, run, log)
      return if change.merged? || change.checks_main? || change.moves_data?

      content = change.file_operations.filter_map { |operation, file| file.content if operation == :write && file.path == change.target_path }.first
      return if https_routes(content).empty?

      before_merge(change, run, log) do |workspace|
        file = workspace.join("repo", change.target_path)
        FileUtils.mkdir_p(file.dirname)
        file.write(content)
        problems = origin_problems(change, log, workspace, ansible_host(log, workspace, change.root, change.instance_name), content)
        refuse_unmerged!(change, "#{unlooked(change)} Nothing was merged") if problems.nil?
        problems = problems.reject(&:passing?) if change.opens_reach?
        refuse_unmerged!(change, "#{origin_words(problems)} Nothing was merged") if problems.any?
      end
    end

    # Once the change's rules are there, and before a record moves or cloudflared is given the routes.
    def recheck_origins!(change, log, workspace, host, content)
      problems = origin_problems(change, log, workspace, host, content)
      why = problems.nil? ? unlooked(change) : origin_words(problems)
      raise Runs::Failure.new("refused", "#{why} No route or DNS record was changed") if why.present?
    end

    def unlooked(change)
      return Runs::Reach.words(@reach_problem, change.instance_name) if @reach_problem

      "Whether the certificates of #{change.instance_name}'s new routes are right couldn't be checked. Read the log, then try again."
    end

    # The role's own look, just before it writes: its words in place of Ansible's recap.
    def refuse_reported_origins!(run, content, after:)
      problems = reported_origins(run, https_routes(content), after:)
      raise Runs::Failure.new("refused", "#{origin_words(problems)} The tunnel's routes are as they were") if problems.present?
    end
  end
end
