module Runs
  # A rename's Ansible from inside its apply run (INSTANCE-RENAME), with AnsibleWork's helpers, as Runs::VolumeAnsible is for a
  # volume: whether the console gets in before anything is merged, the tunnels that route to the instance, its hostname, and
  # its SSH host key, which moves to its new name in the worker's known_hosts.
  #
  # The instance is reached at the address its guest tools report, checked to be on its tenant's network, with its name in
  # the inventory as the host key alias, so no step waits for DNS. Its key is never trusted afresh: only
  # the one pinned already is taken, before the merge and after it.
  class RenameAnsible
    include AnsibleWork
    include OriginWork

    READS_REPORTS = true # what a tunnel held back (Runs::OriginWork)

    SAID = "OP_WORKS_HOSTNAME ".freeze

    def initialize(run:, integrations:, credentials:, ssh_user:)
      @run = run
      @integrations = integrations
      @credentials = credentials
      @ssh_user = ssh_user
    end

    # Why the console can't get into the instance, with sudo, under the name it still has, or nil. Only by a key it has
    # pinned: after the merge no other is taken, so one it never had would leave its hostname as it was.
    def reach(change, log, workspace)
      name = change.renamed_from
      host = connect!(change, log, workspace, name, vsphere_names: [ name ], pinned: true)
      return log_in_first(change.root, name) if pinned(log, workspace, host).empty?

      recap = playbook(log, workspace, host, {}, check: false, file: "hostname.yml", tags: %w[reach])
      reason(recap, name) unless recap&.finished?
    end

    # No key is pinned: nothing has logged in to it yet. Its disk check does, taking its key on first use as every day's
    # does, so it is started here rather than left to the day's, or to a button that only an instance with services has.
    def log_in_first(tenant, name)
      Runs.check_sizes!(tenant:, name:, actor: Audit::SYSTEM)
      check = Run.where(job_type: "size_check", root: tenant).where("parameters->>'instance' = ?", name).order(:id).last
      "The console hasn't logged in to #{name} before, so it can't tell that it is #{name}. It is doing that now, by measuring its disks (run ##{check.id}): approve again once that is done"
    end

    # Its new hostname. Returns why it couldn't be changed, in the play's own words when it gave some, or nil.
    def change_hostname(change, log, workspace)
      name = change.instance_name
      host = connect!(change, log, workspace, name, vsphere_names: [ name, change.renamed_from ], pinned: true)
      names = { "hostname_name" => name, "hostname_fqdn" => change.dns_to,
                "hostname_old_names" => [ change.rename_left.fetch("hostname"), *change.hosts_names["names"] ].uniq, "hostname_old_fqdns" => change.hosts_names["dns"].to_a }
      recap = playbook(log, workspace, host, {}, check: false, file: "hostname.yml", extra_vars: names)
      return if recap&.finished?

      said = play_messages(@run, SAID).last&.delete_prefix(SAID) unless @reach_problem
      said ? "Its hostname couldn't be changed: #{said.squish}" : reason(recap, name)
    end

    # Its new DNS name as the origin of the routes to it, on one tunnel: the tunnel role alone, as main has all of it.
    # check: whether it would work, changing nothing, before the merge. The tunnel is reached as in any run, unless it is on
    # the renamed instance itself: never at the address of the instance an earlier playbook was for. Returns why not, or nil.
    def update_tunnel(change, log, workspace, tenant, name, check: false)
      disconnect
      if tenant == change.root && [ change.renamed_from, change.instance_name ].include?(name) then host = connect!(change, log, workspace, name, vsphere_names: [ change.instance_name, change.renamed_from ], pinned: true)
      else host = ansible_host(log, workspace, tenant, name)
      end
      routes = Array(@hostvars["cloudflare_tunnel_routes"]).map { _1.except("origin") }
      after = @run.log_lines.maximum(:position) || 0
      recap = playbook(log, workspace, host, {}, check:, tags: [ ServiceCatalog::TUNNEL ], extra_vars: OriginWork::HOLD.merge(routes_read(tenant, name, routes)))
      return reason(recap, name) unless recap&.finished?

      note_held!(change, name, routes, log, after:) unless check
      nil
    end

    # The key pinned for one name in the worker's known_hosts, now for another, under the file's lock. Written before the
    # old line goes, so a worker that stops between the two loses nothing; done already, it does nothing.
    def move_host_key(log, workspace, from, to)
      return if from == to
      raise Runs::Failure.new("refused", "the inventory's names for it (#{from}, #{to}) aren't host names") unless [ from, to ].all? { HOST_NAME.match?(_1) }

      known = self.class::KNOWN_HOSTS.()
      File.open("#{known}.lock", File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        keys = pinned(log, workspace, from)
        if keys.empty?
          raise Runs::Failure.new("error", "the worker has no pinned SSH host key for #{from}") if pinned(log, workspace, to).empty?

          next
        end
        forget(log, workspace, to) # an earlier instance's of that name
        File.open(known, "a") { |file| keys.each { file.puts("#{to} #{_1}") } }
        forget(log, workspace, from)
        log.console("Its pinned SSH host key is #{to}'s now.")
      end
    end

    private

    # Where the next playbooks connect: the instance's own address. vsphere_names: what vSphere may call it now, first the
    # likeliest. Returns its name in the inventory.
    def connect!(change, log, workspace, name, vsphere_names:, pinned: false)
      disconnect
      host = ansible_host(log, workspace, change.root, name, renaming: true)
      raise Runs::Failure.new("refused", "the inventory's name for #{name} (#{host}) isn't a host name") unless HOST_NAME.match?(host)

      where, addresses = vm_network(change, Tenant.by_key(change.root))
      raise Runs::Failure.new("refused", "the console knows no network #{name}'s address must be on, so it can't be checked") unless addresses

      guest = VsphereGuestinfo.new(settings: @integrations.fetch("vsphere").settings, password: @credentials.fetch("vsphere"), beat: -> { @run.beat! || raise(Runs::Ended) })
      address = vsphere_names.uniq.lazy.filter_map { guest.ipv4(_1) }.first
      unless address && addresses.cover?(IPAddr.new(address).to_i)
        raise Runs::Failure.new("refused", "#{name}'s guest tools report #{address || 'no address'}#{", not one in #{where}" if address}")
      end

      @ansible_address, @host_key_alias, @pinned_only = address, host, pinned
      log.console("#{name} answers at #{address}.")
      host
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the worker couldn't read #{name}'s address over the vSphere API (#{log.mask(e.message)})")
    end

    # The next playbook connects as any other run does.
    def disconnect = @ansible_address = @host_key_alias = @pinned_only = nil

    def reason(recap, name)
      return Runs::Reach.words(@reach_problem, name).delete_suffix(".") if @reach_problem

      "Ansible didn't finish on #{name} (#{recap ? "#{recap.unreachable} unreachable, #{recap.failed} failed" : 'no recap'})"
    end

    # The keys pinned for a host, each its type and itself, whether or not the file hides its names.
    def pinned(log, workspace, host)
      found = workspace.join("ssh/pinned")
      ansible_env(workspace) # makes ssh/ and the known_hosts file
      command(log, timeout: 1.minute).run([ "ssh-keygen", "-F", host, "-f", self.class::KNOWN_HOSTS.().to_s ], chdir: workspace.to_s, allow_failure: true, stdout_to: found.to_s)
      found.read.lines.grep_v(/\A(?:#|@|\s*\z)/).map { _1.strip.split(" ", 2).last }.uniq
    end

    def forget(log, workspace, host)
      known = self.class::KNOWN_HOSTS.()
      command(log, timeout: 1.minute).run([ "ssh-keygen", "-R", host, "-f", known.to_s ], chdir: workspace.to_s, allow_failure: true)
      FileUtils.rm_f("#{known}.old")
    end

    def command(log, **options) = Runs::Command.new(log, on_tick: -> { @run.beat! }, **options)
  end
end
