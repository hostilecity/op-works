module Runs
  # The fleet agent as a service (FLEET-AGENT-SERVICE, FR-1.3, FR-4.1; ADR 0015 as amended): what the Ansible jobs that
  # install it or read it share. Only on the worker, with the Fleet Security integration's service credential (ADR 0003).
  #
  # Before a run that installs the agent (a services apply, or a requested VM's first install) plays it, the worker makes
  # sure Fleet Security has a host for the VM and, unless that host is enrolled already, gets a one-time token for it:
  #
  # - the instance's stored host (Instance#fleet_host_id): enrolled, nothing is asked (the role finds the agent and changes
  #   nothing); pending, a new token for it, which undoes any earlier one; retired, revoked or gone, a new host;
  # - otherwise it pre-registers the VM's name, stores the new host's id on the instance before the token is redeemed (so
  #   a failed install is retried with the same host), and uses its token. A name Fleet Security has already: a pending host
  #   the console pre-registered and no other instance holds gets a new token; an enrolled one gets none (an agent
  #   enrolled before the console stored ids: the role finds it and changes nothing, and Remove says to retire it by hand);
  #   any other is refused with what to do.
  #
  # A rebuilt instance's install (VOLUME-REBUILD; owner, 2026-12-21) keeps the instance's host: while Fleet Security has it
  # enrolled with the old machine's agent (last seen no later than the rebuild's apply), it is re-enrolled
  # (hosts:reenroll, ADR 0015 as amended) and its token goes to the new VM's agent. A host seen since is the new agent's,
  # left as it is.
  #
  # The token reaches the play only through its environment (OP_WORKS_FLEET_TOKEN), masked in the log first, and the role
  # hands it to the agent's stdin from a task with no_log: never git, a services file, a log, Activity or a command line.
  module FleetEnrollment
    AGENT = ServiceCatalog::FLEET_AGENT
    NOT_READY = "Fleet Security isn't set up in Settings, Integrations".freeze
    # An enrolled host with no agent on the VM can't be enrolled again: it needs retiring first. The role says so when it
    # finds no agent (it gets the host's id, OP_WORKS_FLEET_HOST_ID). An offline host is only a warning here: an agent that
    # is installed but down (crashed, the VM was off) is left as it is, and the apply must go on.
    # What the role prints when it was given a token but found an agent enrolled already (AnsibleWork#play_messages).
    ENROLLED_ALREADY = "op-works-fleet-agent: enrolled already".freeze
    OFFLINE = "Fleet Security has host #%<id>d offline: if its agent is installed, it is left as it is; if not, the play says to retire " \
              "#%<id>d in Fleet Security first".freeze

    private

    # The Fleet Security credential, opened when the integration is ready, for secrets_for; nothing when it isn't, and a run
    # that needs it says why then (fleet_ready!). Never fails the run by itself: most services runs don't need it.
    def fleet_secrets
      return {} unless Integrations::FleetCmdb.ready?

      integration = Integration.for("fleet_cmdb")
      credential = integration.credential
      @fleet = Integrations::FleetCmdb.new(settings: integration.settings, credential:, beat: -> { @run.beat! })
      @fleet_url = integration.settings.fetch("url")
      { "fleet_cmdb_credential" => credential }
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      @fleet_problem = "Fleet Security's saved credential can't be opened by this worker: save it again in Settings, Integrations"
      {}
    rescue Runs::Failure => e # the public-name guard (Integrations::FleetCmdb.new)
      @fleet_problem = e.message
      {}
    end

    def fleet_ready!
      raise Runs::Failure.new("refused", "The fleet agent needs Fleet Security: #{@fleet_problem || NOT_READY}") unless @fleet
    end

    # The environment the fleet_agent role reads for the VM named name in tenant: the agent API's address, and a token,
    # or, when Fleet Security has the VM's host enrolled already, that host's id (not a secret), so the role can say what to
    # do if the agent isn't there. {} when content (its services file) doesn't list the agent.
    # rebuilt: the rebuild whose install this is, or nil.
    def fleet_env(log, tenant, name, content, rebuilt: nil)
      return {} unless listed?(content)

      fleet_ready!
      instance = Instance.current.find_by(tenant:, name:) or raise Runs::Failure.new("refused", "#{name} isn't an instance in #{Tenants::Roots.label(tenant)} now")
      release_installable!(instance, content, rebuilt)
      token, enrolled = fleet_token(log, instance, rebuilt)
      env = { "OP_WORKS_FLEET_SERVER" => @fleet_url }
      return env.merge("OP_WORKS_FLEET_HOST_ID" => enrolled.to_s) unless token

      log.add_secret("fleet_token", token)
      env.merge("OP_WORKS_FLEET_TOKEN" => token)
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "Fleet Security couldn't be reached: #{e.message}")
    rescue Integrations::FleetCmdb::Refused => e
      raise Runs::Failure.new(%w[unauthorized scope_required overloaded rate_limited].include?(e.code) ? "error" : "refused", FleetCmdbWork.explain(e))
    end

    # Before anything is pre-registered (review of #337): an install needs a release Fleet Security offers for the VM, the
    # one its services file chose (owner, 2026-12-17). A file from before the version input names none, and a release
    # may have left Fleet Security's offer since; either is refused unless Fleet Security has the VM's host enrolled already,
    # whose agent the role leaves as it is, so no pending host is left behind by an install that couldn't run.
    # A rebuilt instance has no agent, enrolled host or not: it is installed again, so its release must be offered.
    def release_installable!(instance, content, rebuilt)
      version = agent_version(content)
      offer = Integrations::FleetReleases.offer(family: instance.family) if version
      return if offer&.include?(version) || (rebuilt.nil? && agent_enrolled?(instance))

      reason = if version.nil?
        "#{instance.name}'s services file names no fleet agent release (it was written before the release was chosen at install), and Fleet Security has no enrolled host for it: " \
          "remove the fleet agent and install it again, which offers Fleet Security's releases"
      elsif offer.problem
        "Fleet Security's agent releases can't be read, so fleet agent #{version} can't be checked: #{offer.problem}. Apply again"
      else
        "fleet agent #{version} isn't a release Fleet Security offers for #{instance.name} any more (#{offer.versions.join(', ')}): remove the fleet agent and install it again"
      end
      raise Runs::Failure.new("refused", "#{reason}. Nothing was pre-registered in Fleet Security")
    end

    # The release the services file chose for the agent, or nil.
    def agent_version(content)
      inputs = YAML.safe_load(content.to_s)[AGENT]
      inputs.is_a?(Hash) ? inputs["version"].to_s.presence : nil
    end

    # Whether Fleet Security has an enrolled (active) host for the VM: its stored host, or one under its name (an agent
    # enrolled before the console stored ids).
    def agent_enrolled?(instance)
      return true if instance.fleet_host_id && stored_host(instance)&.enrollment_state == "active"

      @fleet.hosts(instance.name).any? { _1.enrollment_state == "active" }
    end

    # Whether a services file's content lists the agent.
    def listed?(content)
      services = YAML.safe_load(content.to_s)
      services.is_a?(Hash) && services.key?(AGENT)
    rescue Psych::Exception
      false
    end

    # [token, nil], or [nil, the enrolled host's id].
    def fleet_token(log, instance, rebuilt = nil)
      stored = instance.fleet_host_id && stored_host(instance)
      case stored&.enrollment_state
      when "active"
        return reenroll(log, instance, stored) if rebuilt && old_machine?(stored, rebuilt)

        return enrolled(log, instance, stored)
      when "pending"
        log.console("Fleet Security's host ##{stored.id} for #{instance.name} is pending: asking for a new one-time token for it.")
        @fleet_issued = stored.id
        return [ writing_to_fleet { @fleet.enrollment_token(stored.id) }.token, nil ]
      end
      preregister(log, instance)
    end

    # Whether the active host's agent is the old machine's: last seen no later than the old VM was off for the rebuild
    # (Runs::VolumeSequence#rebuild_apply), with a margin for the clocks. The new VM's agent reports only once a token is
    # redeemed, long after. Not recorded, it can't be told: no.
    CLOCK_MARGIN = 2.minutes

    def old_machine?(host, rebuilt)
      recorded = rebuilt.rebuild_identity.to_h["recorded_at"]&.then { Time.iso8601(_1) } or return false
      host.last_seen_at.nil? || host.last_seen_at <= recorded + CLOCK_MARGIN
    rescue ArgumentError
      false
    end

    # A token never redeemed (the play failed before the agent's role) leaves the host pending, and Fleet Security gives the
    # API no second one: reenroll takes only an active host (409 host_not_active), enrollment_token only one that never
    # enrolled (409 host_enrolled, which FleetCmdbWork.explain says how to get past). A token from Fleet Security's dashboard,
    # used on the new VM by hand, makes the host active with an agent seen since the old VM was off (its installer ends
    # with a heartbeat), so Retry finds it enrolled and leaves it as it is.
    #
    # The rebuilt instance keeps its host (owner, 2026-12-21): re-enrolled, its token for the new VM's agent. Not kept as
    # an issued host: it is the instance's own, never retired as unused (drop_unused_host).
    def reenroll(log, instance, host)
      log.console("Fleet Security has #{instance.name}'s host ##{host.id} enrolled with the agent of the instance the rebuild replaced: re-enrolling it, so the new instance's " \
                  "agent keeps the host.")
      [ writing_to_fleet { @fleet.reenroll(host.id) }.token, nil ]
    rescue Integrations::FleetCmdb::Refused => e
      raise unless e.code == "not_found"

      # Fleet Security shows any credential the host, but re-enrolls only those its own lineage pre-registered.
      raise Runs::Failure.new("refused", "Fleet Security's host ##{host.id} for #{instance.name} wasn't pre-registered with the console's current service credential, but with an " \
                                         "earlier one or by hand, so the console can't re-enroll it: retire host ##{host.id} in Fleet Security, then Retry, which pre-registers a new one")
    end

    # The stored host is enrolled: no token. Offline, a warning: the role decides by what is on the VM.
    def enrolled(log, instance, host)
      log.console("Warning: #{format(OFFLINE, id: host.id)}.") if host.liveness == "offline"
      log.console("Fleet Security has #{instance.name}'s host ##{host.id} enrolled: no token is needed, and an agent that runs is left as it is.")
      [ nil, host.id ]
    end

    # Around each write to Fleet Security before the play: a change's apply records that it touched something
    # (Runs::ServiceApplyJob).
    def writing_to_fleet = yield

    # The instance's stored host, or nil when Fleet Security has no such host any more.
    def stored_host(instance)
      @fleet.read_host(instance.fleet_host_id)
    rescue Integrations::FleetCmdb::Refused => e
      raise unless e.code == "not_found"

      nil
    end

    # A new host for the VM's name, its id stored before the token is used; or the host Fleet Security has under that name.
    # [token, nil], or [nil, an enrolled host's id].
    def preregister(log, instance)
      name = instance.name
      log.console("Pre-registering #{name} in Fleet Security")
      issued = begin
        writing_to_fleet { @fleet.preregister(name:, hostname: name, description: "Installed by the Homelab Cloud console (tenant #{instance.tenant_label}).") }
      rescue Integrations::FleetCmdb::Refused => e
        raise unless e.code == "host_exists" && e.host_id

        return existing(log, instance, e.host_id)
      end
      instance.update_columns(fleet_host_id: issued.host.id)
      @fleet_issued = issued.host.id
      log.console("Fleet Security host ##{issued.host.id} is pending; its one-time token goes to this run alone (it expires #{issued.expires_at.utc.iso8601}).")
      [ issued.token, nil ]
    end

    # Fleet Security has a host with the VM's name already (409 host_exists): [its token, nil], or [nil, its id] when enrolled.
    def existing(log, instance, id)
      holder = Instance.current.where(fleet_host_id: id).where.not(id: instance.id).first
      if holder && ChangeRequest.renamed_to(holder.tenant, holder.name) # its host keeps its first name until it is renamed there (INSTANCE-RENAME)
        raise Runs::Failure.new("refused", "Fleet Security's host ##{id} is #{holder.name}'s, which was renamed: rename the host to #{holder.name} in Fleet Security, don't retire it. " \
                                           "Then apply again")
      end
      if holder
        raise Runs::Failure.new("refused", "Fleet Security's host ##{id} is #{holder.name}'s, in #{holder.tenant_label}: nothing was taken from it. Retire it in Fleet Security, " \
                                           "or check #{holder.name}")
      end

      host = @fleet.read_host(id)
      if host.enrollment_state == "active"
        log.console("Warning: #{format(OFFLINE, id:)}.") if host.liveness == "offline"
        if (renamed = ChangeRequest.renamed_away(instance.name))
          raise Runs::Failure.new("refused", "Fleet Security's host ##{id} is named #{instance.name}, which #{renamed} was before its rename. If it is #{renamed}'s, rename the host to #{renamed} " \
                                             "in Fleet Security, don't retire it. Then apply again")
        end
        log.console("Fleet Security has an enrolled host named #{instance.name} (##{id}) that the console didn't record for this instance: no token is asked. If its agent runs here, " \
                    "nothing changes, and Remove can't retire it (retire it in Fleet Security by hand); if not, retire host ##{id} in Fleet Security and apply again.")
        return [ nil, id ]
      end
      unless host.managed && host.enrollment_state == "pending"
        raise Runs::Failure.new("refused", "Fleet Security already has a host named #{instance.name} (##{id}, #{host.enrollment_state}) that the console can't use. " \
                                           "Retire it in Fleet Security, then apply again")
      end

      log.console("Fleet Security already has a pending host named #{instance.name} (##{id}) the console pre-registered: asking for a new token for it.")
      issued = writing_to_fleet { @fleet.enrollment_token(id) }
      instance.update_columns(fleet_host_id: id)
      @fleet_issued = id
      [ issued.token, nil ]
    end

    # After the play, when the worker issued a token for this run but the role found an agent enrolled already (under a
    # host the console didn't record, such as one enrolled before the console stored ids, maybe under another hostname):
    # the pending host it made or renewed is retired in Fleet Security and forgotten on the instance, so no phantom host is
    # left or taken for the VM's (review of #313). The VM's real host stays unrecorded: Remove leaves it to retire by hand.
    def drop_unused_host(run, log, tenant, name)
      id = @fleet_issued
      return unless id && play_messages(run, ENROLLED_ALREADY).any?

      Instance.where(tenant:, name:, fleet_host_id: id).update_all(fleet_host_id: nil, fleet_liveness: nil, fleet_read_at: nil)
      @fleet.retire(id, hostname: name)
      log.console("#{name}'s agent was enrolled already, under a host the console didn't record: Fleet Security host ##{id}, which this run pre-registered, " \
                  "is retired again and not kept. Remove of the agent on #{name} leaves its real host to retire in Fleet Security by hand.")
    rescue Integrations::Http::Unreachable, Integrations::FleetCmdb::Refused => e
      log.console("#{name}'s agent was enrolled already, so Fleet Security host ##{id}, which this run pre-registered, isn't kept; retiring it failed " \
                  "(#{e.message}): retire it in Fleet Security by hand.")
    end

    # After a run that installed or checked the agent: whether Fleet Security has the host online, for its card. A failure
    # here never fails the run: the card says when it was last read.
    def read_liveness(log, tenant, name)
      instance = Instance.current.find_by(tenant:, name:)
      return unless @fleet && instance&.fleet_host_id && !instance.stopped_here?

      host = @fleet.read_host(instance.fleet_host_id)
      instance.update_columns(fleet_liveness: host.liveness || host.enrollment_state, fleet_read_at: Time.current)
    rescue Integrations::Http::Unreachable, Integrations::FleetCmdb::Refused => e
      log.console("Couldn't read #{name}'s host in Fleet Security (#{e.message}); its card shows the last reading.")
    end
  end
end
