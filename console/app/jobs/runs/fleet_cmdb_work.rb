module Runs
  # What the Fleet Security job types share (ADR 0015): a change request of the kinds it takes, the Fleet Security integration's service
  # credential opened here on the worker alone (ADR 0003) and masked in the log, and the change told when the run fails,
  # whichever way it fails, so its page says why and offers to try again. Fleet Security audits every write itself (its ADR
  # 0033); the console's audit log has the run.
  module FleetCmdbWork
    extend ActiveSupport::Concern

    included do
      parameter :tenant, :tenant
      validate_parameters do |values|
        change = ChangeRequest.find(values["change_request"])
        next { "change_request" => "is for another tenant" } unless change.root == values["tenant"]

        next { "change_request" => "is a #{change.kind}, not a #{self::KINDS.join(' or ')}" } unless self::KINDS.include?(change.kind)

        next { "change_request" => "is #{change.state.humanize(capitalize: false)}, not applied" } if change.kind == "retire" && !change.applied?

        { "change_request" => "doesn't remove the fleet agent" } if change.kind == "services" && !change.removes_agent?
      end
      # One Fleet Security run per change at a time.
      limits_concurrency to: 1, key: ->(run_id) { "fleet_cmdb:#{Run.find(run_id).parameters['change_request']}" }, duration: 15.minutes
    end

    def secrets_for(run)
      failing(change_request(run)) do
        integration = Integration.for("fleet_cmdb")
        raise Runs::Failure.new("error", "Fleet Security isn't set up in Settings, Integrations") unless integration.set_up?

        credential = begin
          integration.credential
        rescue CredentialBox::Unreadable, CredentialBox::NoKey
          raise Runs::Failure.new("error", "Fleet Security's saved credential can't be opened by this worker: save it again in Settings, Integrations")
        end
        @fleet = Integrations::FleetCmdb.new(settings: integration.settings, credential:, beat: -> { run.beat! })
        { "fleet_cmdb_credential" => credential }
      end
    end

    private

    def change_request(run) = @change ||= ChangeRequest.find(run.parameters.fetch("change_request"))

    # Tells the change when the block fails, then lets the run fail as usual.
    def failing(change)
      yield
    rescue Integrations::Http::Unreachable => e
      message = "Fleet Security couldn't be reached: #{e.message}"
      change.fleet_failed!(message)
      raise Runs::Failure.new("error", message)
    rescue Integrations::FleetCmdb::Refused => e
      message = explain(e)
      change.fleet_failed!(message)
      raise Runs::Failure.new("refused", message)
    rescue Runs::Failure, StandardError => e
      change.fleet_failed!(e.is_a?(Runs::Failure) ? masked(e.message) : "the worker hit an error (#{e.class.name.demodulize})")
      raise
    end

    def explain(refused) = FleetCmdbWork.explain(refused)

    # Fleet Security's refusals the jobs don't handle themselves, in words an operator can act on (also the services
    # apply's, Runs::FleetEnrollment).
    def self.explain(refused)
      case refused.code
      when "unauthorized"
        "Fleet Security refused the console's service credential: it expired, or was revoked or replaced. Save the current one in Settings, Integrations"
      when "scope_required"
        "the console's service credential lacks the scope this needs (hosts:read, hosts:preregister, hosts:reenroll and hosts:retire). Replace keeps a credential's " \
          "scopes, so this needs a new credential in Fleet Security; the hosts the console pre-registered with the old one are then retired there by hand"
      when "host_enrolled"
        # Only Fleet Security's dashboard issues another token for such a host (Enrollment::IssueToken; its API answers 409).
        "Fleet Security's host has had an agent, so it gives no new token: a re-enrollment a rebuild started is waiting for a token that was never redeemed. " \
          "To keep the host and its history, use Re-enroll, Issue one-time token on it in Fleet Security, install the agent on the instance with that token as Fleet Security shows, " \
          "and once the installer has finished, Retry. Or retire the host in Fleet Security, then Retry, which pre-registers a new one"
      when "overloaded", "rate_limited"
        "Fleet Security is busy#{" (it asked to wait #{refused.retry_after} seconds)" if refused.retry_after}: try again"
      else refused.message
      end
    end
  end
end
