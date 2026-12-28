module Runs
  # Reads OPNsense's aliases, read-only, with the OPNsense integration (ACCESS-EGRESS, FR-6.5), and records the owner's
  # (OpnsenseAlias), so the Access card can offer them for egress without the web app calling OPNsense. Daily, and Sync
  # now on an instance's Access card.
  class AliasSyncJob < RunJob
    job_type "alias_sync"
    limits_concurrency to: 1, key: ->(_run_id) { "alias_sync" }, duration: 15.minutes

    def secrets_for(_run)
      @integration = Integration.for("opnsense")
      raise Runs::Failure.new("error", "OPNsense isn't set up in Settings, Integrations") unless @integration.set_up?

      @credential = begin
        @integration.credential
      rescue CredentialBox::Unreadable, CredentialBox::NoKey
        raise Runs::Failure.new("error", "OPNsense's saved credential can't be opened by this worker: save it again in Settings, Integrations")
      end
      Integrations::Checks::Opnsense.secrets(@credential, "opnsense_api_key")
    end

    def execute(run, log)
      rows = Integrations::OpnsenseAliases.new(@integration, @credential, beat: -> { run.beat! }).rows
      kept = OpnsenseAlias.record!(rows)
      summary = "Read #{rows.size} aliases from OPNsense; recorded #{kept} of the owner's."
      run.update_columns(summary:)
      log.console(summary)
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", log.mask(e.message))
    end
  end
end
