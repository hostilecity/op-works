module Runs
  # Restart services (MOVE-RESTARTS-SERVICES, FR-6.7, FR-4.2): a VM's Docker daemon and its long-lived containers,
  # restarted so they take the VM's current network settings, and their resolvers checked. Started when a move of a VM
  # whose services file lists docker is done (Runs::MoveWork#moved_on), and from the instance's Docker tab
  # (SERVICE-TABS-DOCKER), all of them or one container alone, which leaves Docker and the others running. ansible/services_restart.yml waits for a runner job, stops the containers in reverse order, restarts
  # docker.service, checks dockerd is active, starts them in order (dependencies, apps, kamal-proxy last) and checks
  # each one's upstream resolvers from the host. A failure fails the run, which offers Retry on its page; a move it
  # follows stays done.
  #
  # Where the worker connects (spec item 5): right after a move the VM's DNS name can still resolve to its old address
  # for its time to live, so for a new tenant's VM the run reads the address its guest tools report and connects there,
  # refusing one outside the tenant's pool, with the DNS name as the host key alias so its pinned key still applies. A
  # legacy tenant has no pool: its VMs are reached by their DNS name, as other runs reach them.
  class ServicesRestartJob < RunJob
    include AnsibleWork

    job_type "services_restart"
    NEEDED = %w[github_app vm_access vsphere].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :container, :container, optional: true
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    MARKER = "OP_WORKS_SERVICES_RESTART ".freeze
    READS_REPORTS = true
    UNKNOWN = "The console can't tell whether they are all back.".freeze
    # A problem that is only of its lookups: it runs.
    NAMES = /resolv|getent/
    HOST = /\A[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?\z/i

    DOCKER_DOWN = "Docker didn't start again, so none of its containers run.".freeze
    # How the summary of one that stopped before it touched a container ends, or is.
    NOTHING = /[Nn]othing was restarted\.\z|isn't there any more\.\z|so it wasn't restarted\.\z|was replaced by [^ ]+?(, which (isn't running|is paused): .+)?\.\z|\ADocker isn't running\.\z/

    # Whether a finished restart may have touched a container: its play began, as its log says however it ended, and it
    # isn't known to have stopped before that.
    # name: whether it may have touched that one. A restart of all that reported did only where a line of its log (line) is
    # that container's.
    def self.touched?(run, name = nil)
      return false if NOTHING.match?(run.summary.to_s) || !run.log_lines.where("text LIKE '$ ansible-playbook services_restart.yml%'").exists?
      return true if name.nil? || run.parameters["container"] || unreported?(run)

      run.log_lines.where("starts_with(text, ?)", "#{name}: ").exists?
    end

    # One that ended with no line for each container.
    def self.unreported?(run) = run.failed? && (run.summary.blank? || [ UNKNOWN, DOCKER_DOWN ].include?(run.summary))

    # Whether how it ended isn't known: cut off, at its time limit, or without a report.
    def self.unknown?(run) = run.failed? && touched?(run) && (run.summary.blank? || run.summary == UNKNOWN)

    # Whether one that touched the container may have left it down.
    def self.left_down?(run, name)
      return false unless run.failed?
      return true if unknown?(run) || run.summary == DOCKER_DOWN

      run.summary[/\A(.+?) didn't start again\./, 1].to_s.split(/, and |, | and /).include?(name)
    end

    def secrets_for(run) = super.merge("vsphere_password" => @credentials["vsphere"])

    def execute(run, log)
      tenant, name, @container = run.parameters.values_at("tenant", "instance", "container")
      # Whoever started it: restarting this Docker would stop the worker doing it.
      fail!(run, "refused", "#{name} runs this console: nothing was restarted.") if MoveRequest.console_named?(tenant, name)

      request = @request = DockerRequest.new(instance: Instance.current.find_by(tenant:, name:), place: run)
      if run.started_by_type == "operator"
        stop = request.stop
        fail!(run, "refused", "#{stop} Nothing was restarted.") if stop
        request.take_turn!(run)
      end

      # A container that isn't running is only started where the last restart that touched it left it so.
      extra_vars = { services_restart_container: @container, services_restart_retry: request.retries?(@container, before: run) } if @container
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        reach!(log, host, Tenant.by_key(tenant), name)
        recap = @recap = playbook(log, workspace, host, {}, check: false, file: "services_restart.yml", extra_vars:)
        # The play's first task only signs in: past it, what was restarted isn't known.
        fail!(run, "check_failed", "#{name} can't be reached. Nothing was restarted.") if recap&.unreachable&.positive? && recap.ok.zero?
        fail!(run, "check_failed", UNKNOWN) unless recap&.finished?

        finished(run, log, name, reported(run))
      end
    ensure
      Runs.read_docker!(tenant:, name:, actor: Audit::SYSTEM) if @recap
    end

    private

    # The address to connect to, for a VM in a tenant with a pool: what its guest tools report, in that pool.
    def reach!(log, host, tenant, name)
      return log.console("#{tenant.name} is a legacy tenant, with no address pool: connecting to #{host} by its DNS name.") if tenant.legacy?

      raise Runs::Failure.new("refused", "the inventory's name for #{name} (#{host}) isn't a host name") unless HOST.match?(host)

      guest = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! || raise(Runs::Ended) })
      address = guest.ipv4(name)
      rail = Instance.current.find_by(tenant: tenant.key, name:)&.then { tenant.rail_of(_1) } || tenant.rail
      first, last = rail.pool_range
      unless address && (first.to_i..last.to_i).cover?(IPAddr.new(address).to_i)
        raise Runs::Failure.new("refused", "#{name}'s guest tools report #{address || 'no address'}, not one in tenant #{tenant.name}'s #{rail.cidr}: nothing was restarted. " \
                                           "Try again once it has its address there")
      end

      @ansible_address = address
      @host_key_alias = host
      log.console("Connecting to #{host} at #{address}, the address its guest tools report on #{rail.cidr}, with its pinned host key.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the worker couldn't read #{name}'s address over the vSphere API (#{log.mask(e.message)}): nothing was restarted. Try again once it can")
    end

    def finished(run, log, name, report)
      fail!(run, "refused", "A GitHub job was still running after 30 minutes. Nothing was restarted.") if report["busy"]
      if report["error"].present?
        said = "#{report['error'].to_s.first(300).delete_suffix('.')}."
        log.console(said)
        fail!(run, "error", said.start_with?("The restart script stopped") ? UNKNOWN : said) # part way, so which are back isn't known
      end

      docker = report["docker"].is_a?(Hash) ? report["docker"] : {}
      containers = Array(report["containers"]).grep(Hash)
      unless docker["active"]
        Array(docker["journal"]).last(20).each { log.console("  journal: #{_1.to_s.first(300)}") }
        log.console("docker.service is #{docker['state'].to_s.first(20).presence || 'in an unknown state'}.")
        fail!(run, "check_failed", DOCKER_DOWN)
      end

      containers.each { log.console(line(_1)) }
      fail!(run, "check_failed", trouble(run, containers)) if containers.any? { _1["problem"].present? }

      summary = restarted(containers)
      run.update_columns(summary:)
      log.console(summary)
    end

    def restarted(containers)
      return "Docker restarted. It had no containers to restart." if containers.empty?

      down = containers.filter_map { _1["down_seconds"] }.max&.ceil
      what = containers.one? ? containers.first["name"] : "#{containers.size} containers"
      "#{what} restarted.#{" Down for #{down} #{'second'.pluralize(down)}#{' at most' unless containers.one?}." if down}"
    end

    # What is wrong with those that have a problem, and that the others are back. An app's that the restart before this one
    # left down too needs a deploy.
    def trouble(run, containers)
      bad, good = containers.partition { _1["problem"].present? }
      up, down = bad.partition { NAMES.match?(_1["problem"]) }
      said = []
      said << "#{down.map { _1['name'] }.to_sentence} didn't start again." if down.any?
      said << "#{up.map { _1['name'] }.to_sentence} restarted, but can't look up names." if up.any?
      said << (good.one? ? "The other one did." : "The other #{good.size} did.") if down.any? && up.empty? && good.any?
      stuck = down.select { _1["kind"] == "app" && @request.retries?(_1["name"], before: run) }
      said << "Deploy again to bring back #{stuck.map { _1['name'] }.to_sentence}." if stuck.any?
      said.join(" ")
    end

    # One container's line: its name, what was done, how long it was down, and its check.
    def line(container)
      down = container["down_seconds"] ? ", down #{container['down_seconds']} s" : ""
      resolvers = Array(container["resolvers"]).join(", ").presence || "none"
      check = container["problem"].presence || "resolvers #{resolvers}#{', getent ok' if container['getent'] == 'ok'}#{', no getent in its image' if container['getent'] == 'none'}"
      "#{container['name']}: #{container['action']}#{down}; #{check}"
    end

    # Ends the run as failed, its reason in words as its summary.
    def fail!(run, reason, message)
      run.update_columns(summary: message)
      raise Runs::Failure.new(reason, message)
    end

    def reported(run)
      message = play_messages(run, MARKER).last or raise Runs::Failure.new("error", "The play reported nothing.")
      report = JSON.parse(message.delete_prefix(MARKER))
      raise Runs::Failure.new("error", "The play's report isn't the shape services_restart.yml prints.") unless report.is_a?(Hash)

      report
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape services_restart.yml prints.")
    end
  end
end
