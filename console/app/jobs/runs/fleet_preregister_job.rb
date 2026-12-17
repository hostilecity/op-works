module Runs
  # Pre-registers a requested VM's host in fleet-cmdb (ADR 0015, FR-2.2): the step before its pull request opens, for a
  # request with the fleet agent. The one-time token fleet-cmdb returns is masked in the log, sealed to the worker on the
  # change (never stored in clear), and given to the propose and apply runs as the VM's sensitive Terraform variable, so
  # it reaches the VM's user data and nothing else (ADR 0008). Then the propose run starts.
  #
  # A retry is safe. If fleet-cmdb already has a host with this hostname (409 host_exists, after an answer that was lost,
  # or for a merged change whose token expired), the job asks for a new token for that host, which fleet-cmdb gives only
  # when the console pre-registered it and it has never enrolled; earlier tokens for it stop working. So it reuses the
  # host only when it is this change's own, or no live change holds it: another change's sealed token is never undone
  # behind its back (review R107-B2).
  class FleetPreregisterJob < RunJob
    include FleetCmdbWork

    job_type "fleet_preregister"
    KIND = "request".freeze
    parameter :change_request, :change_request, state: %w[proposing]

    def execute(run, log)
      change = change_request(run)
      failing(change) do
        raise Runs::Failure.new("refused", "change ##{change.id} doesn't install the fleet agent") unless change.token_variable

        hostname = change.instance_name
        log.console("Pre-registering #{hostname} in fleet-cmdb")
        issued = obtain(change, hostname, log)
        log.add_secret("fleet_token", issued.token)
        started = ChangeRequest.transaction do
          change.registered!(host_id: issued.host.id, token: issued.token, expires_at: issued.expires_at) &&
            Runs.start!(job_type: "propose", parameters: { root: change.root, change_request: change.id }, actor: run.starter)
        end
        raise Runs::Failure.new("refused", "the change moved on while fleet-cmdb answered: its token wasn't kept") unless started

        log.console("fleet-cmdb host ##{issued.host.id} is pending; its one-time token is sealed to this worker until the apply " \
                    "(it expires #{issued.expires_at.utc.iso8601}). Opening the pull request next.")
      end
    end

    private

    def obtain(change, hostname, log)
      @fleet.preregister(name: hostname, hostname:, description: "Requested in the Homelab Cloud console (change ##{change.id}, tenant #{Tenants::Roots.label(change.root)}).")
    rescue Integrations::FleetCmdb::Refused => e
      raise refused(e, hostname) unless e.code == "host_exists" && e.host_id

      held_elsewhere!(change, e.host_id, hostname)
      log.console("fleet-cmdb already has a host named #{hostname} (##{e.host_id}): asking for a new token, which it gives only for a pending host the console pre-registered")
      new_token(change, e.host_id, hostname)
    end

    # Another change that holds the host: open, merged (its VM may exist, or be created by a later apply), or still
    # holding a sealed token it may use (review R107-S1).
    def held_elsewhere!(change, id, hostname)
      return if id == change.fleet_host_id

      others = ChangeRequest.where(kind: "request", fleet_host_id: id).where.not(id: change.id)
      holder = others.where(state: ChangeRequest::OPEN).or(others.where.not(merged_at: nil)).or(others.where.not(token_box: nil)).first
      return unless holder

      raise Runs::Failure.new("refused", retired_since(holder, id, hostname) ||
        "fleet-cmdb's host #{hostname} (##{id}) belongs to change ##{holder.id}, which is still in progress or merged: nothing was taken from it. " \
        "Finish or reject that change, or request another name")
    end

    # When the holder's VM was retired since, by a later retire whose fleet-cmdb step didn't retire the host, that retire
    # is the way out (review R107-S2).
    def retired_since(holder, id, hostname)
      return unless holder.merged_at

      retire = ChangeRequest.where(kind: "retire", target_path: holder.target_path).where("merged_at > ?", holder.merged_at).order(merged_at: :desc).first or return
      "fleet-cmdb's host #{hostname} (##{id}) is the old instance's: change ##{retire.id} retired that instance, but not its host in fleet-cmdb. " \
        "Use \"Retire in fleet-cmdb again\" on change ##{retire.id}, or retire host ##{id} in fleet-cmdb, then pre-register again"
    end

    def new_token(change, id, hostname)
      @fleet.enrollment_token(id)
    rescue Integrations::FleetCmdb::Refused => e
      raise refused(e, hostname, id, merged: change.merged?)
    end

    def refused(error, hostname, id = nil, merged: false)
      message = case error.code
      when "not_found"
        "fleet-cmdb already has a host named #{hostname} (##{id}) that the console didn't pre-register. Retire it in fleet-cmdb, or request another name"
      when "host_enrolled"
        if merged # the apply created the VM before it stopped, and its agent enrolled (review R107-5)
          "fleet-cmdb's host #{hostname} (##{id}) has enrolled: the instance exists and its agent runs, so it needs no new token. Refresh Instances to see it; " \
            "this change needs nothing more"
        else
          "fleet-cmdb's host #{hostname} (##{id}) has enrolled an agent already, so it isn't a new instance's. Retire it in fleet-cmdb first, or request another name"
        end
      when "host_retired" then "fleet-cmdb's host #{hostname} (##{id}) was retired while the console asked for its token: pre-register again"
      when "too_many_pending_hosts"
        "the console has as many pending hosts that never enrolled as fleet-cmdb allows it. Finish or retire some in fleet-cmdb, then pre-register again"
      else explain(error)
      end
      Runs::Failure.new(%w[unauthorized scope_required overloaded rate_limited].include?(error.code) ? "error" : "refused", message)
    end
  end
end
