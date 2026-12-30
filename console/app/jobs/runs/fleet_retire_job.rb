module Runs
  # Retires an applied retire's host in Fleet Security (ADR 0015, FR-2.3), after the apply destroyed the VM, so a failure
  # here never touches the VM change: the change stays applied, and its page says what happened. Also an applied services
  # change's that removed the fleet agent, once Ansible uninstalled it (FLEET-AGENT-SERVICE): then the instance's stored
  # host id is cleared, so a reinstall pre-registers a new host.
  #
  # It retires only the host the console pre-registered for this VM, by the id the instance stored (fleet_host_id,
  # copied onto the change when the retire opened, or when the Remove's apply uninstalled the agent). Fleet Security's ids never change, and a replaced credential keeps its hosts (its ADR
  # 0033), so the id names this VM's host and no other, even if the name has been requested again since (review
  # R107-B1). Without a stored id (a VM enrolled by hand, or with a token pasted before ADR 0015), the hostname is looked
  # up only to tell the operator what Fleet Security has; nothing is retired by name.
  class FleetRetireJob < RunJob
    include FleetCmdbWork

    job_type "fleet_retire"
    KINDS = %w[retire services].freeze
    # A retire's once applied (its VM gone); a Remove's from its apply on, once Ansible has uninstalled the agent.
    parameter :change_request, :change_request, state: %w[applied applying failed]

    def execute(run, log)
      change = change_request(run)
      failing(change) do
        hostname = change.instance_name
        change.fleet_host_id ? retire(change, log, change.fleet_host_id, hostname) : describe(change, log, hostname)
      end
    end

    private

    # A renamed instance's host keeps its first name until the owner renames it in Fleet Security (INSTANCE-RENAME), so its
    # hostname is the one Fleet Security has for that id. Any other's is the instance's, and one that isn't is told.
    def retire(change, log, id, name)
      hostname = name
      hostname = @fleet.read_host(id).hostname if ChangeRequest.renamed_to(change.root, name)
      log.console("Retiring Fleet Security host ##{id}, which the console pre-registered for #{hostname}")
      @fleet.retire(id, hostname:)
      finish(change, log, "retired", "Retired #{hostname} in Fleet Security (##{id}); its agent credential is revoked.")
    rescue Integrations::FleetCmdb::Refused => e
      case e.code
      when "host_retired" then finish(change, log, "retired", "Fleet Security's host ##{id} for #{hostname} was retired already.")
      when "not_found"
        finish(change, log, "by_hand", "Fleet Security's host ##{id} for #{hostname} isn't the console's to retire any more (its credential was revoked " \
                                       "or made anew rather than replaced): retire it in Fleet Security.")
      when "hostname_mismatch"
        finish(change, log, "by_hand", "Fleet Security's host ##{id} isn't named #{hostname} any more, so nothing was retired: check it in Fleet Security.")
      else raise
      end
    end

    # What Fleet Security has under the hostname, for the operator: one page (50 hosts) is enough, since any host there
    # means "retire it by hand", and none means "check by hand under another name".
    def describe(change, log, hostname)
      log.console("The console didn't pre-register #{hostname}'s host: looking it up in Fleet Security, to say what to retire by hand")
      ids = @fleet.hosts(hostname).map { "##{_1.id}" }
      if ids.empty?
        finish(change, log, "absent", "Fleet Security has no host with the hostname #{hostname}. If its agent was enrolled under another name, retire that host in Fleet Security.")
      else
        finish(change, log, "by_hand", "The console didn't pre-register #{hostname}'s host, so it doesn't retire it. Fleet Security has #{ids.to_sentence} with " \
                                       "that hostname: retire the instance's host there.")
      end
    end

    def finish(change, log, state, note)
      log.console(note)
      raise Runs::Failure.new("refused", "the change moved on while Fleet Security answered") unless change.fleet_done!(state, note)
      return unless state == "retired"

      Instance.where(tenant: change.root, name: change.instance_name, fleet_host_id: change.fleet_host_id).update_all(fleet_host_id: nil, fleet_liveness: nil, fleet_read_at: nil)
    end
  end
end
