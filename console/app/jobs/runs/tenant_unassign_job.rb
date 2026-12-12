module Runs
  # Unassigns a deleting tenant's interface in OPNsense (ACCESS-SEGMENTS part 5, ADR 0021 section 5, "Deleting"), with
  # the OPNsense integration's key and nothing else, between the change that drops its rules and the one that removes
  # its VLAN device: takes it out of Kea's interfaces, then clears the assignment's lock, deletes it and applies
  # (Integrations::Opnsense#kea_stop!, #unassign!). Only an interface described t_<project> and on a VLAN device is ever
  # touched. One already gone, or never assigned (a fallback cancelled before the owner's hand step), is fine.
  #
  # step unassign is the worker's try. If OPNsense refuses (a key without Interfaces: Assignments), the tenant's note
  # says what to undo by hand, and step verify checks the owner's hand step with a read: the interface is no longer
  # assigned. Either way the tenant's next step, the remove change, is proposed.
  class TenantUnassignJob < RunJob
    job_type "tenant_unassign"
    parameter :project, :project
    parameter :step, :choice, in: %w[unassign verify]
    limits_concurrency to: 1, key: ->(_run_id) { "opnsense_assign" }, duration: 30.minutes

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
      tenant = Tenant.find_by(project: run.project)
      raise Runs::Failure.new("refused", "#{run.project} has no tenant waiting for its interface to be unassigned") unless tenant&.state == "deleting" && tenant.deletion_step == :unassign

      @client = Integrations::Opnsense.new(settings: @integration.settings, credential: @credential, beat: -> { run.beat! })
      name = tenant.interface_name
      run.parameters.fetch("step") == "verify" ? verify(tenant, name, log) : unassign(tenant, name, log)
      Tenant.transaction do
        tenant.unassigned!
        change = tenant.advance_deletion!(actor: run.starter)
        summary = "#{name} is unassigned; change ##{change.id} removes its VLAN device and port group."
        run.update_columns(summary:)
        log.console(summary)
      end
    rescue Integrations::Opnsense::Unavailable, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{log.mask(e.message)}: nothing more was unassigned by this run; try it again from the project's page")
    end

    private

    def unassign(tenant, name, log)
      begin
        log.console(@client.kea_stop!(name:) ? "Took #{name} out of Kea's interfaces." : "Kea didn't serve #{name}.")
      rescue Integrations::Opnsense::Refused => e
        raise unless e.message.start_with?("no interface is described")

        log.console("No interface is described #{name}: nothing for Kea to stop serving.")
      end
      log.console(@client.unassign!(name:) ? "Unassigned #{name} and applied it." : "#{name} wasn't assigned: nothing to unassign.")
    rescue Integrations::Opnsense::Refused => e
      message = log.mask(e.message)
      tenant.update!(note: "#{message}. Unassign #{name} by hand: in OPNsense, take it out of Services, Kea DHCPv4's interfaces, then in Interfaces, " \
                           "Assignments, clear its lock and delete it. Then confirm it on the project's page.")
      raise Runs::Failure.new("refused", "#{message}: unassign #{name} by hand as the project's page shows, then confirm it there")
    end

    # The owner's hand step, checked with a read: no assignment is described name any more. A key that can't read
    # assignments can't check it: the owner's word is taken, and the run says so.
    def verify(tenant, name, log)
      found = @client.assignment(name)
      raise Runs::Failure.new("refused", "#{name} is still assigned as #{found.identifier}: unassign it in OPNsense first") if found

      log.console("OPNsense lists no interface described #{name}.")
    rescue Integrations::Opnsense::Forbidden => e
      log.console("OPNsense's key can't read the assignments to check it (#{log.mask(e.message)}): taking the owner's word that #{name} is unassigned.")
    end
  end
end
