module Runs
  # What the jobs that run Ansible share (P4-INSTALL, ADR 0009): a clone of the repository (Runs::TerraformWork's git
  # helpers), the VM access integration's key, the service secrets a host's inputs name, and ansible-playbook limited to
  # that host. The key and the secrets reach Ansible only through the environment and a 0600 file in the run's workspace,
  # and are masked in the log.
  #
  # Where the key goes is not git's to say (as in TerraformWork): the user, key, port and SSH options are extra variables,
  # which beat any inventory, group_vars, play keyword or ansible.cfg, and an inventory that sets an ansible_ variable
  # for the host is refused. Host keys are trusted on first use and kept in the worker's storage (KNOWN_HOSTS): a key that
  # changes later fails the run, as a VM created again under the same name has new ones. ssh-keygen -R <host> -f
  # storage/ssh/known_hosts in the worker container forgets the old one (docs/runbooks/console-setup.md). The one
  # exception is a rebuild's own volumes run, after its apply replaced the VM (with_rebuilt_host_key), which never
  # forgets the pinned key before it has reached the new VM.
  #
  # A run connects to the inventory's name, but for a while after a request created the VM (NEW_FOR): a resolver asked for
  # the name before its record was there may remember "no such name" for up to half an hour. Then it connects to the
  # address the VM's guest tools report over the vSphere API, on its tenant's own network. What is trusted stays the same:
  # the key is pinned and checked under the instance's own DNS name (HostKeyAlias), never the address, in the shared file,
  # on first use for a new VM and as pinned from then on. An inventory name that isn't that name is never paired with the
  # address (own_name?), so no key is pinned under another name.
  module AnsibleWork
    extend ActiveSupport::Concern
    include TerraformWork

    ANSIBLE_TIMEOUT = 45.minutes
    # Whether the run reads a report the play prints with debug (play_messages). A debug result is an "ok" one, which
    # the default callback hides with the rest unless ok hosts are shown, so such runs show them (2026-12-11: every
    # backup check failed with "The play reported nothing").
    READS_REPORTS = false
    # The collections ansible/requirements.yml pins, installed in the image (Dockerfile). Only these: no user or system
    # path, and not Python's (ANSIBLE_COLLECTIONS_SCAN_SYS_PATH).
    COLLECTIONS_PATH = "/opt/ansible/collections"
    KNOWN_HOSTS = -> { Rails.root.join("storage/ssh/known_hosts") }
    # Environment names a service secret may not take: they would steer Ansible, ssh, git or the interpreters.
    RESERVED_ENV = /\A(?:PATH|HOME|LANG|LC_\w*|TERM|SHELL|USER|TMPDIR|ANSIBLE_\w*|GIT_\w*|SSH_\w*|LD_\w*|PYTHON\w*|DYLD_\w*|OP_WORKS_\w*)\z/
    RECAP = /\A(?<host>\S+)\s+:\s+ok=(?<ok>\d+)\s+changed=(?<changed>\d+)\s+unreachable=(?<unreachable>\d+)\s+failed=(?<failed>\d+)/
    ENV_LOOKUP = /lookup\('env',\s*'(?<name>[A-Z][A-Z0-9_]{0,62})'\)/
    # An inventory host name the worker may write into known_hosts, or pass as a host key alias.
    HOST_NAME = /\A[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?\z/i
    # How long a new or rebuilt instance's guest tools may take to report its address.
    ADDRESS_WAIT = 10.minutes
    ADDRESS_POLL = 5
    # How long after its request was merged an instance is new: its apply, its first install and Cloudflare's 30 minutes.
    NEW_FOR = 2.hours

    # status: ansible-playbook's exit status, which is not 0 when a host failed or was unreachable, or the play stopped.
    Recap = Data.define(:ok, :changed, :unreachable, :failed, :status) do
      def initialize(status: 0, **rest) = super

      def finished? = unreachable.zero? && failed.zero? && status.zero?
    end

    def secrets_for(run)
      open_integrations!
      @ssh_user = @integrations.fetch("vm_access").settings.fetch("user")
      github_secrets.merge(Integrations::Checks::VmAccess.secrets(@credentials["vm_access"], "vm_access_key"))
    end

    private

    # The inventory's name for the VM called name in the tenant (its key), from the clone's inventory, or Runs::Failure.
    # The playbooks after it connect to that name, or to a new instance's address (reach_new). by_name: the caller says
    # where itself. renaming: a rename's own run, which says itself which key it takes (Runs::RenameAnsible).
    def ansible_host(log, workspace, tenant, name, by_name: false, renaming: false)
      @ansible_address = @host_key_alias = @pinned_only = nil # an earlier host's, in the same run
      out = workspace.join("inventory.json")
      ansible(log).run([ "ansible-inventory", "--list" ], env: ansible_env(workspace), chdir: workspace.join("repo/ansible").to_s, stdout_to: out.to_s)
      inventory = JSON.parse(out.read)
      hosts = inventory.dig("_meta", "hostvars").to_h.select { |_, vars| vars["instance_tenant"] == tenant && vars["instance_name"] == name }
      raise Runs::Failure.new("refused", "the inventory has no host for #{name} in #{Tenants::Roots.label(tenant)}") if hosts.empty?

      @hostvars = hosts.values.first
      steering = @hostvars.keys.grep(/\Aansible_/)
      raise Runs::Failure.new("refused", "the inventory sets #{steering.sort.join(', ')} for #{name}: where Ansible connects is the worker's to say") if steering.any?

      host = hosts.keys.first
      pin_renamed!(tenant, name, host) unless renaming
      reach_new(log, host, tenant, name) unless by_name
      host
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "ansible-inventory gave no inventory")
    end

    # After a DNS rename (HostKeyRule): no run but its own connects until the pinned key has moved to the new name, and then
    # only that key is taken: one that couldn't be moved is put there by hand (docs/runbooks/console-setup.md), never taken
    # on trust.
    def pin_renamed!(tenant, name, host)
      rule = HostKeyRule.for(tenant, name, host)
      raise Runs::Failure.new("refused", rule.unfinished.host_key_refusal(host)) if rule.unfinished

      @pinned_only = true if rule.pinned
    end

    # The request that created the instance, while it is new (NEW_FOR), or nil.
    def creating_request(tenant, name)
      ChangeRequest.where(kind: "request", state: "applied", root: tenant, target_path: Generated::Writer.path_for(tenant, name)).where(merged_at: NEW_FOR.ago..).order(:id).last
    end

    # A new instance's address for the runs that follow its first install (its check, its tunnel's, runner's and
    # PostgreSQL's reads, disk sizes), whose name may not be known yet. One that can't be read, or isn't on its tenant's
    # network, is never used: those runs go by name, as they do for any other instance.
    def reach_new(log, host, tenant, name)
      change = creating_request(tenant, name) or return
      return log.console("#{name} is new, but the inventory's name for it (#{host}) isn't its own: connecting by that name.") unless own_name?(host, change)

      vsphere = Integration.for("vsphere")
      return unless vsphere.set_up? && HOST_NAME.match?(host)

      password = vsphere.credential
      log.add_secret("vsphere_password", password)
      address = guest_reader(vsphere.settings, password).ipv4(name)
      _, addresses = vm_network(change, Tenant.by_key(tenant))
      return log.console("#{name} is new, but its guest tools report no address on its tenant's network: connecting by name.") unless address && addresses&.cover?(IPAddr.new(address).to_i)

      @ansible_address = address
      @host_key_alias = host
      log.console("#{name} is new: connecting to #{host} at #{address}, the address its guest tools report.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable, CredentialBox::Unreadable, CredentialBox::NoKey => e
      log.console("#{name} is new, but its address couldn't be read over the vSphere API (#{log.mask(e.message)}): connecting by name.")
    end

    # Whether the inventory's name for the VM the change created or rebuilt is its own DNS name, in its own zone: the one
    # main gives it now, which a rename of the DNS name alone may have changed since. A file from before VM-DNS-ZONE says no
    # zone, so there is nothing to compare. When the last merged change deleted its file, only someone else can have put it
    # back: its name isn't the console's to know.
    def own_name?(host, change)
      _, values = last_written(change)
      return false unless values

      own = Generated::InstanceFile.full_dns_name(values)
      own.nil? || own == host
    end

    # [the last merged change of the instance's file, the values it wrote, or nil when it wrote none].
    def last_written(change)
      name = change.instance_name
      last = ChangeRequest.merged_newest_first.where(target_path: Generated::Writer.path_for(change.root, name)).first || change
      [ last, last.files.filter_map { _1["write"] }.find { _1["name"] == name } ]
    end

    # Why the inventory's name isn't taken as the instance's, and what puts it right: the inventory reads main's file, so only
    # that file can.
    def refuse_other_name!(host, change, name, stopped)
      last, values = last_written(change)
      unless values
        raise Runs::Failure.new("refused", "#{name}'s file is on main, but its last change here (##{last.id}, #{last.title}) deleted it: #{stopped}. Remove the file from main, then request #{name} again")
      end

      own = Generated::InstanceFile.full_dns_name(values)
      raise Runs::Failure.new("refused", "main's file calls #{name} #{host}, but change ##{last.id} named it #{own}: #{stopped}. Put that name back in the file on GitHub, then Retry")
    end

    def guest_reader(settings, password) = VsphereGuestinfo.new(settings:, password:, beat: -> { @run.beat! || raise(Runs::Ended) })

    # The service secrets the host's inputs name, as environment variables, each masked in the log first. Refuses when
    # one isn't set in Settings, Service secrets: Ansible would set an empty password.
    def secret_env(log)
      names = @hostvars.to_json.scan(ENV_LOOKUP).flatten.uniq.sort
      reserved = names.grep(RESERVED_ENV)
      raise Runs::Failure.new("refused", "#{reserved.join(', ')} can't be a service secret's name: it would steer the run") if reserved.any?
      secrets = ServiceSecret.where(name: names).index_by(&:name)
      missing = names - secrets.keys
      raise Runs::Failure.new("refused", "#{missing.join(', ')} #{missing.one? ? 'isn\'t' : 'aren\'t'} set in Settings, Service secrets") if missing.any?

      found = names.to_h do |name|
        value = secrets.fetch(name).value
        log.add_secret("service_secret_#{name}", value)
        [ name, value ]
      end
      found.merge(backup_env(log))
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "a service secret can't be opened by this worker: set it again in Settings, Service secrets")
    end

    # For a host with backup_agent (ADR 0018): the Backup bucket's name, the age recipient, and only the key its method
    # needs: the create-only writer for pg_dump, or pgBackRest's key and the instance's repository passphrase. All masked
    # first; none is ever in git or a services file.
    def backup_env(log)
      method = @hostvars["backup_agent_method"]
      return {} unless method

      integration = Integration.for("backup_bucket")
      raise Runs::Failure.new("refused", "backup_agent needs the Backup bucket: set it up in Settings, Integrations") unless integration.set_up?

      credential = begin
        integration.credential
      rescue CredentialBox::Unreadable, CredentialBox::NoKey
        raise Runs::Failure.new("error", "the Backup bucket's keys can't be opened by this worker: save them again in Settings, Integrations")
      end
      Integrations::BackupBucket.secrets(credential, "backup_bucket").each { |name, value| log.add_secret(name, value) }
      bundle = Integrations::BackupBucket.parse(credential)
      env = { "OP_WORKS_BACKUP_BUCKET" => integration.settings.fetch("bucket"),
              "OP_WORKS_AGE_RECIPIENT" => Integrations::BackupBucket.recipient(bundle["age_identity"]) }
      return env.merge("OP_WORKS_BACKUP_WRITER_KEY" => bundle["writer"].to_json) unless method == "pgbackrest"

      passphrase = Integrations::BackupBucket.passphrase(bundle["age_identity"], backup_folder)
      log.add_secret("pgbackrest_passphrase", passphrase)
      env.merge("OP_WORKS_BACKUP_PGBACKREST_KEY" => bundle["pgbackrest"].to_json, "OP_WORKS_PGBACKREST_PASSPHRASE" => passphrase)
    rescue Integrations::BackupBucket::Unreadable => e
      raise Runs::Failure.new("error", "the Backup bucket can't be used: #{e.message}. Test it in Settings, Integrations")
    end

    # The host's folder in the Backup bucket: its instance's name, or its first one once it was renamed (INSTANCE-RENAME).
    def backup_folder = @hostvars["backup_agent_folder"] || @hostvars.fetch("instance_name")

    # ansible-playbook for one host: --check changes nothing. No --diff: it prints rendered templates, which can hold a
    # secret in a form the log can't mask. The service secrets come first, so none can replace the worker's own settings.
    # Returns the host's recap from this command's own lines in the log, with its exit status, or nil when they have none
    # (cut, or Ansible stopped before it): an earlier playbook's recap in the same run is never taken for it.
    #
    # tags: only these roles' plays. extra_vars: role variables this run alone sets (a minor upgrade's postgres_pull),
    # given before the connection, which still beats them.
    #
    # An instance with Cloudflare Tunnel is given who is in maintenance too (INSTANCE-MAINTENANCE), in a check as well: its
    # role uses it only for an instance's first route there, or with no record of its own.
    #
    # On the console's own instance the services playbook never runs the roles that can restart or recreate what the worker
    # is using (KEPT_ON_CONSOLE), whatever they have become on main: a check can't be asked instead, since it says nothing of
    # a plain command. The one task outside them that redeploys PostgreSQL is refused by its role (backup_agent_keep_postgres),
    # and ansible/tests/test_console_kept.py finds any other. kept: only those roles, in a check, to say what differs.
    def playbook(log, workspace, host, env, check:, file: "playbook.yml", tags: nil, extra_vars: nil, kept: false)
      raise ArgumentError, "Docker and PostgreSQL are only ever checked on the console's own instance" if kept && !check

      services = file == "playbook.yml"
      extra_vars = Maintenance.playbook_vars(Array(@hostvars["cloudflare_tunnel_routes"]).map { _1["vm"] }).merge(extra_vars.to_h) if services && @hostvars.to_h.key?("cloudflare_tunnel_tunnel_name")
      tags = KEPT_ON_CONSOLE if kept
      skipped = KEPT_ON_CONSOLE if services && console_host? && !kept
      extra_vars = { "backup_agent_keep_postgres" => true }.merge(extra_vars.to_h) if skipped
      argv = [ "ansible-playbook", file, "--limit", host, *([ "--tags", tags.join(",") ] if tags), *([ "--skip-tags", skipped.join(",") ] if skipped), *([ "--extra-vars", extra_vars.to_json ] if extra_vars),
               "--extra-vars", "@#{connection_vars(workspace)}", *("--check" if check) ]
      after = @run.log_lines.maximum(:position) || 0
      status = ansible(log).run(argv, env: env.merge(ansible_env(workspace)), chdir: workspace.join("repo/ansible").to_s, allow_failure: true, shown: argv.map { MaintenanceAnswer.brief(_1) })
      @reach_problem = Runs::Reach.problem(@run, after:)
      recap(host, after:, status:) || (NOTHING_LEFT if file == "playbook.yml" && @nothing_listed && status.to_i.zero? && no_hosts_left?(after))
    end

    # Docker's and PostgreSQL's roles, by their tags in playbook.yml.
    KEPT_ON_CONSOLE = %w[docker postgres].freeze
    KEPT_WORDS = "Docker and PostgreSQL stay as they are: the console runs on them.".freeze

    # Whether the host the last inventory gave is the console's own instance.
    def console_host? = MoveRequest.console_named?(@hostvars["instance_tenant"], @hostvars["instance_name"])

    # playbook.yml on an instance whose services file lists no service, as after the last one is removed: its inventory
    # groups have no such host, so Ansible skips every play and leaves no recap line, having done all there is to do.
    NOTHING_LEFT = Recap.new(ok: 0, changed: 0, unreachable: 0, failed: 0)

    # content: main's services file, or the change's.
    def nothing_listed?(content) = YAML.safe_load(content.to_s).blank?

    def no_hosts_left?(after)
      lines = @run.log_lines.where(stream: "out").where("position > ?", after)
      lines.where(text: "skipping: no hosts matched").exists? && lines.where("text LIKE 'TASK [%'").none?
    end

    # Fails the run when the last playbook couldn't get into the instance, or use sudo there, saying what to do.
    def refuse_unreached!(name, plan_again: false)
      raise Runs::Failure.new("check_failed", Runs::Reach.words(@reach_problem, name), plan_again:) if @reach_problem
    end

    # The connection, as extra variables (the highest precedence): user, key, port and SSH options. A run that read the
    # VM's address itself (@ansible_address: reach_vm!, reach_new, Runs::ServicesRestartJob) connects there, with the inventory's name as the
    # host key alias, so the key pinned for that name still applies.
    def connection_vars(workspace)
      path = workspace.join("ssh/connection.json")
      ansible_env(workspace) # writes the key and makes ssh/
      vars = { "ansible_user" => @ssh_user, "ansible_port" => 22, "ansible_ssh_private_key_file" => workspace.join("ssh/key").to_s,
               "ansible_ssh_args" => ssh_args(workspace), "ansible_ssh_common_args" => "", "ansible_ssh_extra_args" => "",
               "ansible_ssh_host_key_checking" => true, "ansible_connection" => "ssh" }
      vars["ansible_host"] = @ansible_address if @ansible_address
      File.write(path, vars.to_json, perm: 0o600)
      path
    end

    # known_hosts: the shared file, but a rebuild's first contact, which pins into a file of its own run
    # (with_rebuilt_host_key). After a DNS rename only a key pinned already is taken (@pinned_only: pin_renamed!, and the
    # rename's own runs, Runs::RenameAnsible).
    #
    # @fresh_connection: a connection of its own for each task, shared with none before it, and the console's key alone
    # (Runs::SshKeysJob), so that getting in says that the key is on the instance now.
    def ssh_args(workspace)
      shared = @fresh_connection ? "-o ControlMaster=no -o ControlPath=none -o IdentityAgent=none" : "-o ControlMaster=auto -o ControlPersist=60s -o ControlPath=#{workspace.join('ssh')}/cm-%C"
      "-o UserKnownHostsFile=#{@first_contact_hosts || self.class::KNOWN_HOSTS.()} -o StrictHostKeyChecking=#{HostKeyRule.checking(@pinned_only && !@first_contact_hosts)} -o IdentitiesOnly=yes " \
        "#{shared}#{" -o HostKeyAlias=#{@host_key_alias}" if @host_key_alias}"
    end

    # A rebuild's volumes run (VOLUME-REBUILD; owner, 2026-12-21; review of #359), around its first contact with the new
    # VM (the block): only while the change's apply marked it (host_key_retrust_at), the play connects to the address the
    # VM's guest tools report over the vSphere API, in its tenant's pool, with the inventory's name as the host key alias,
    # and pins the key it is offered into a known_hosts file of this run's own (accept-new). The shared file is left as
    # it is meanwhile, so the old key stays pinned and every other run still fails on the new one. Only once the play
    # finished does the new key replace that host's line in the shared file, its fingerprint logged, and the mark clear;
    # otherwise nothing changes, and Retry tries again. Returns what the block returns.
    #
    # What remains is trust on first use: the key pinned is whichever answers at that address in that first contact.
    def with_rebuilt_host_key(change, log, workspace, host, tenant:, name:)
      return yield unless change&.kind == "rebuild" && change.applied? && change.host_key_retrust_at

      reach_vm!(log, host, change, Tenant.by_key(tenant), name, stopped: "its new SSH host key isn't trusted", first_contact: true)
      ansible_env(workspace) # makes ssh/
      first = workspace.join("ssh/first_contact_known_hosts")
      FileUtils.touch(first)
      @first_contact_hosts = first
      result = begin
        yield
      ensure
        @first_contact_hosts = @ansible_address = @host_key_alias = nil
      end
      result&.finished? ? trust_rebuilt_key!(change, log, workspace, host, first) : log.console("#{name}'s run didn't finish, so its new SSH host key isn't trusted yet: Retry tries again.")
      result
    end

    # Where a VM the change created or rebuilt is: what its guest tools report, waited for, and only on the network its
    # file puts it on: its tenant's pool, or a legacy tenant's network's /24 (Tenants.legacy_subnet). Any other address, such as a second
    # card's, is refused, and so is a tenant or a network the console doesn't know (review of #359). The play connects
    # there, with the inventory's name as the host key alias, so its key is pinned or checked under that name.
    # - A request's volumes run and first install: the worker's resolver may not know the new name yet.
    # - A rebuild's volumes run (first_contact), which trusts the new SSH host key, and the services install after it: the
    #   rebuild may have changed the address (its first rebuild gives an instance a MAC address of its own; owner,
    #   2026-12-21), and its DNS record may still give the old one.
    # stopped: what wasn't done, for a failure's words.
    def reach_vm!(log, host, change, tenant, name, stopped:, first_contact: false)
      raise Runs::Failure.new("refused", "the inventory's name for #{name} (#{host}) isn't a host name") unless HOST_NAME.match?(host)
      refuse_other_name!(host, change, name, stopped) unless own_name?(host, change)

      where, addresses = vm_network(change, tenant)
      raise Runs::Failure.new("refused", "the console knows no network #{name}'s address must be on, so it can't be checked: #{stopped}") unless addresses

      guest = guest_reader(@integrations.fetch("vsphere").settings, @credentials.fetch("vsphere"))
      deadline = Time.current + ADDRESS_WAIT
      address = nil
      until (address = guest.ipv4(name)) || Time.current > deadline
        @run.beat! || raise(Runs::Ended)
        sleep(ADDRESS_POLL)
      end
      unless address && addresses.cover?(IPAddr.new(address).to_i)
        raise Runs::Failure.new("refused", "#{name}'s guest tools report #{address || 'no address'}#{", not one in #{where}" if address}: " \
                                           "#{stopped}. Retry once it has its address")
      end

      @ansible_address = address
      @host_key_alias = host
      log.console("Connecting to #{host} at #{address}, the address its guest tools report#{', to trust its new SSH host key on first contact' if first_contact}.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the worker couldn't read #{name}'s address over the vSphere API (#{log.mask(e.message)}): #{stopped}. Retry once it can")
    end

    # The network a new or rebuilt VM's address must be on, in words, and its addresses as a range of integers; nil when
    # there is none to check against.
    def vm_network(change, tenant)
      return nil unless tenant

      unless tenant.legacy?
        rail = tenant.rail_for(change.rail)
        first, last = rail.pool_range
        return [ "tenant #{tenant.name}'s #{rail.cidr}", first.to_i..last.to_i ]
      end
      network = change.files.first.dig("write", "network") || "public" # as Generated::InstanceFile takes a file without one
      subnet = (Tenants.legacy_subnet(network) if Tenants::POSTURES.include?(network)) or return nil
      range = IPAddr.new(subnet).to_range
      [ "the legacy #{network} network's #{subnet}", range.first.to_i..range.last.to_i ]
    end

    # The key the first contact pinned replaces the host's line in the shared file; the mark clears.
    def trust_rebuilt_key!(change, log, workspace, host, first)
      found = workspace.join("ssh/first_contact_found")
      command(log, timeout: 1.minute).run([ "ssh-keygen", "-F", host, "-f", first.to_s ], chdir: workspace.to_s, allow_failure: true, stdout_to: found.to_s)
      lines = found.read.lines.grep_v(/\A#/).map(&:strip).reject(&:empty?)
      return log.console("No SSH host key for #{host} was pinned in this run: Retry tries again.") if lines.empty?

      known = self.class::KNOWN_HOSTS.()
      # One rewrite of the shared file at a time, across the worker's processes (review of #359).
      File.open("#{known}.lock", File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        command(log, timeout: 1.minute).run([ "ssh-keygen", "-R", host, "-f", known.to_s ], chdir: workspace.to_s, allow_failure: true)
        File.open(known, "a") { |file| lines.each { file.puts(_1) } }
        FileUtils.rm_f("#{known}.old")
      end
      change.update_columns(host_key_retrust_at: nil)
      log.console("Trusted #{host}'s new SSH host key: #{fingerprints(log, workspace, host, first).join(', ')}.")
    end

    def fingerprints(log, workspace, host, file)
      out = workspace.join("ssh/first_contact_fingerprints")
      command(log, timeout: 1.minute).run([ "ssh-keygen", "-F", host, "-l", "-f", file.to_s ], chdir: workspace.to_s, allow_failure: true, stdout_to: out.to_s)
      out.read.lines.grep_v(/\A#/).map(&:split).filter_map { |_, type, fingerprint| "#{type} #{fingerprint}" if fingerprint&.start_with?("SHA256:") }
    end

    # The messages a play's debug tasks printed that start with marker, in order: Ansible's default output with JSON
    # results (ansible_env sets it) prints each as its own "msg": "..." line. Runs::Failure when one isn't JSON.
    # after: only those past this line of the log.
    def play_messages(run, marker, after: 0)
      lines = run.log_lines.where(stream: "out").where("position > ?", after).where("text LIKE ?", "%\"msg\": \"#{marker}%").order(:position).pluck(:text)
      lines.map { JSON.parse("{#{_1.strip.delete_suffix(',')}}").fetch("msg") }.select { _1.start_with?(marker) }
    rescue JSON::ParserError, KeyError, TypeError
      refuse_cut!(run, marker, lines)
      raise Runs::Failure.new("error", "A line the play printed isn't the shape it prints.")
    end

    # What a report is about, by its marker's first word, where that needs saying.
    REPORTS = { "DOCKER" => "Docker", "POSTGRES" => "PostgreSQL", "PG" => "PostgreSQL", "BACKUPS" => "backup", "BACKUP" => "backup", "RESTORE" => "restore", "RUNNER" => "runner", "SIZE" => "disk",
                "DISK" => "disk", "SERVICES" => "restart", "MAINTENANCE" => "maintenance", "SSH" => "SSH key" }.freeze

    # A report that can't be read because the log couldn't keep it whole says that.
    def refuse_cut!(run, marker, lines)
      return if lines.none? { RunLog.cut?(_1) }

      name = run.parameters["instance"] || run.change_request&.instance_name.presence || "The play"
      raise Runs::Failure.new("error", "#{[ "#{name}'s", REPORTS[marker[/\AOP_WORKS_([A-Z]+)/, 1]], 'report' ].compact.join(' ')} is too long to read.")
    end

    # A play's refusal for disk room ("Not enough free disk ..."), its assertion's own words, which say what to free:
    # raised as the run's refusal instead of a bare recap (restore test, restore, reindex; SERVICE-TABS-POSTGRES).
    ROOM = "Not enough free disk".freeze

    def refuse_for_room!(run)
      room = play_messages(run, ROOM).last
      raise Runs::Failure.new("refused", room.squish) if room
    end

    # What a services change's summary is made from (Runs::ChangeSummary::ServiceRules): the commit's services file against
    # main's, and what the checks said. before: main's file as it was before this change wrote it, or nil once main has the
    # change itself: then what its first check recorded, or for Check and approve, whose file is main's, the file itself.
    # Read when called, so a file that can't be read leaves the change with no summary.
    def services_facts(change, workspace, before, recaps)
      lambda do
        repo = workspace.join("repo")
        catalog = ServiceCatalog.new(repo)
        read = ->(text) { text.blank? ? {} : Generated::ServicesFile.read(text, catalog:) }
        file = repo.join(change.target_path)
        after = read.(file.file? ? file.read : "")
        was = if before then read.(before)
        elsif change.checks_main? then after
        else change.plan_summary.to_h.fetch("services_before") { raise Runs::ChangeSummary::Unknown, "what main had before this change isn't known" }
        end
        Runs::ChangeSummary::ServiceRules::Facts.new(before: was, after:, catalog:, recaps:)
      end
    end

    # On the console's own instance, refuses services that would take away the database the worker uses (ServicesRequest's
    # words), before anything runs.
    # before: main's services before the change, where they are known.
    def refuse_console_restart!(change, services, before: nil)
      refusal = ServicesRequest.console_refusal(change.root, change.instance_name, services, before:) or return
      raise Runs::Failure.new("refused", "#{refusal} Nothing was applied")
    end

    # What a check's recap says, for a change's plan summary.
    def check_summary(recap)
      if recap&.finished?
        found = recap.changed.zero? ? "Ansible's check: nothing would change." : "Ansible's check: #{recap.changed} tasks would change."
        console_host? ? "#{found} #{KEPT_WORDS}" : found
      else
        "Ansible's check didn't finish (#{recap ? "#{recap.unreachable} unreachable, #{recap.failed} failed" : 'no recap'}): a role that isn't installed yet " \
          "often can't be checked past its first tasks. Read the log before approving."
      end
    end

    # The latest recap for host among the lines after position after: the log's last 50, since log_lines is in order.
    def recap(host, after: 0, status: 0)
      lines = @run.log_lines.where(stream: "out").where("position > ?", after).reorder(position: :desc).limit(50).pluck(:text)
      found = lines.lazy.filter_map { RECAP.match(_1.strip) }.find { _1[:host] == host }
      found && Recap.new(ok: found[:ok].to_i, changed: found[:changed].to_i, unreachable: found[:unreachable].to_i, failed: found[:failed].to_i, status: status.to_i)
    end

    def ansible(log) = command(log, timeout: ansible_timeout)

    # How long ansible-playbook may run: the job type's, unless a run needs longer (a Replace, Runs::RestoreJob).
    def ansible_timeout = self.class::ANSIBLE_TIMEOUT

    def ansible_env(workspace)
      ssh = workspace.join("ssh")
      key = ssh.join("key")
      unless key.file?
        FileUtils.mkdir_p(ssh, mode: 0o700)
        File.write(key, @credentials.fetch("vm_access"), perm: 0o600)
      end
      known = self.class::KNOWN_HOSTS.()
      FileUtils.mkdir_p(known.dirname, mode: 0o700)
      FileUtils.touch(known)
      base_env(workspace).merge(
        "ANSIBLE_CONFIG" => workspace.join("repo/ansible/ansible.cfg").to_s,
        "ANSIBLE_COLLECTIONS_PATH" => COLLECTIONS_PATH,
        "ANSIBLE_COLLECTIONS_SCAN_SYS_PATH" => "False",
        "ANSIBLE_REMOTE_USER" => @ssh_user,
        "ANSIBLE_PRIVATE_KEY_FILE" => key.to_s,
        "ANSIBLE_HOST_KEY_CHECKING" => "True",
        "ANSIBLE_SSH_ARGS" => ssh_args(workspace),
        "ANSIBLE_LOCAL_TEMP" => workspace.join("ansible-tmp").to_s,
        "ANSIBLE_RETRY_FILES_ENABLED" => "False",
        "ANSIBLE_NOCOLOR" => "1",
        "ANSIBLE_DISPLAY_SKIPPED_HOSTS" => "False",
        "ANSIBLE_DISPLAY_OK_HOSTS" => self.class::READS_REPORTS ? "True" : "False",
        "ANSIBLE_DEPRECATION_WARNINGS" => "False",
        # ansible-core 2.22.1's own import of DSA from cryptography warns at the top of every run. Only that message, by how
        # it starts: drop this once ansible-core no longer imports it.
        "PYTHONWARNINGS" => "ignore:DSA is deprecated",
        # The output the size and backup checks read their reports from, whatever ansible.cfg says (review R157-6).
        "ANSIBLE_STDOUT_CALLBACK" => "ansible.builtin.default",
        "ANSIBLE_CALLBACK_RESULT_FORMAT" => "json"
      )
    end
  end
end
