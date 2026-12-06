module Runs
  # Retires an applied retire's host in fleet-cmdb (ADR 0014, FR-2.3), after the apply destroyed the VM, so a failure
  # here never touches the VM change: the change stays applied, and its page says what happened and offers to try again.
  #
  # The host is found by the VM's hostname. fleet-cmdb lets the console retire only hosts it pre-registered (its ADR
  # 0033: any other host is 404), so a host enrolled by hand, or with a token pasted before ADR 0014, is left for the
  # operator to retire in fleet-cmdb, and the change says so.
  class FleetRetireJob < RunJob
    include FleetCmdbWork

    job_type "fleet_retire"
    KIND = "retire".freeze
    parameter :change_request, :change_request, state: %w[applied]

    def execute(run, log)
      change = change_request(run)
      failing(change) do
        hostname = change.instance_name
        log.console("Looking for #{hostname} in fleet-cmdb")
        hosts = @fleet.hosts(hostname)
        mine = hosts.select(&:managed)
        next finish(change, log, "absent", "fleet-cmdb has no host named #{hostname}: there is nothing to retire there.") if hosts.empty?
        next by_hand(change, log, hostname, hosts.first.id) if mine.empty?

        retired = mine.map { retire(_1, hostname) }
        next by_hand(change, log, hostname, mine.first.id) if retired.all?(false)

        finish(change, log, "retired", "Retired #{hostname} in fleet-cmdb (##{mine.first.id}); its agent credential is revoked.", host_id: mine.first.id)
      end
    end

    private

    # True when retired, here or already; false when fleet-cmdb says it isn't the console's to retire.
    def retire(host, hostname)
      @fleet.retire(host.id, hostname:)
      true
    rescue Integrations::FleetCmdb::Refused => e
      return true if e.code == "host_retired"
      return false if e.code == "not_found"
      raise Runs::Failure.new("error", explain(e)) unless e.code == "hostname_mismatch"

      raise Runs::Failure.new("refused", "fleet-cmdb's host ##{host.id} isn't named #{hostname} any more: nothing was retired. Check it in fleet-cmdb")
    end

    def by_hand(change, log, hostname, id)
      finish(change, log, "by_hand", "fleet-cmdb's host #{hostname} (##{id}) wasn't pre-registered by the console, so the console can't retire it: retire it in fleet-cmdb.", host_id: id)
    end

    def finish(change, log, state, note, host_id: nil)
      log.console(note)
      raise Runs::Failure.new("refused", "the change moved on while fleet-cmdb answered") unless change.fleet_done!(state, note, host_id:)
    end
  end
end
