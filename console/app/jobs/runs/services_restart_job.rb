module Runs
  # Restart services (MOVE-RESTARTS-SERVICES, FR-6.7, FR-4.2): a VM's Docker daemon and its long-lived containers,
  # restarted so they take the VM's current network settings, and their resolvers checked. Started when a move of a VM
  # whose services file lists docker is done (Runs::MoveWork#moved_on), and from the VM's Services tab for other network
  # changes. ansible/services_restart.yml waits for a runner job, stops the containers in reverse order, restarts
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
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    MARKER = "OP_WORKS_SERVICES_RESTART ".freeze
    READS_REPORTS = true
    HOST = /\A[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?\z/i

    def secrets_for(run) = super.merge("vsphere_password" => @credentials["vsphere"])

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      # As the Services tab, which doesn't offer it: restarting this Docker would stop the worker doing it.
      raise Runs::Failure.new("refused", "#{name} runs this console: nothing was restarted") if MoveRequest.console_named?(tenant, name)

      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        reach!(log, host, Tenant.by_key(tenant), name)
        recap = playbook(log, workspace, host, {}, check: false, file: "services_restart.yml")
        fail!(run, "check_failed", "The restart didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}: try again.") unless recap&.finished?

        finished(run, log, name, reported(run))
      end
    end

    private

    # The address to connect to, for a VM in a tenant with a pool: what its guest tools report, in that pool.
    def reach!(log, host, tenant, name)
      return log.console("#{tenant.name} is a legacy tenant, with no address pool: connecting to #{host} by its DNS name.") if tenant.legacy?

      raise Runs::Failure.new("refused", "the inventory's name for #{name} (#{host}) isn't a host name") unless HOST.match?(host)

      guest = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! || raise(Runs::Ended) })
      address = guest.ipv4(name)
      first, last = tenant.pool_range
      unless address && (first.to_i..last.to_i).cover?(IPAddr.new(address).to_i)
        raise Runs::Failure.new("refused", "#{name}'s guest tools report #{address || 'no address'}, not one in tenant #{tenant.name}'s #{tenant.cidr}: nothing was restarted. " \
                                           "Try again once it has its address there")
      end

      @ansible_address = address
      @host_key_alias = host
      log.console("Connecting to #{host} at #{address}, the address its guest tools report on #{tenant.cidr}, with its pinned host key.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the worker couldn't read #{name}'s address over the vSphere API (#{log.mask(e.message)}): nothing was restarted. Try again once it can")
    end

    def finished(run, log, name, report)
      fail!(run, "refused", "A runner job was still running after 30 minutes, so nothing was restarted. Try again once it ends.") if report["busy"]
      fail!(run, "error", report["error"].to_s.first(300)) if report["error"].present?

      docker = report["docker"].is_a?(Hash) ? report["docker"] : {}
      containers = Array(report["containers"]).grep(Hash)
      unless docker["active"]
        Array(docker["journal"]).last(20).each { log.console("  journal: #{_1.to_s.first(300)}") }
        fail!(run, "check_failed", "Docker on #{name} isn't active after its restart (docker.service is #{docker['state'].to_s.first(20).presence || 'in an unknown state'}): " \
                                   "#{containers.size} containers stopped and none started. Its last journal lines are in the log. Try again once Docker runs.")
      end

      containers.each { log.console(line(_1)) }
      bad = containers.select { _1["problem"].present? }
      if bad.any?
        fail!(run, "check_failed", "Docker on #{name} restarted, but #{bad.map { "#{_1['name']}: #{_1['problem']}" }.join('; ').first(400)}. Try again.")
      end

      summary = containers.empty? ? "Restarted Docker on #{name}; it has no long-lived containers." :
                                    "Restarted Docker and #{containers.size} long-lived #{'container'.pluralize(containers.size)} on #{name}: each resolves through the host's nameservers."
      run.update_columns(summary:)
      log.console(summary)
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
