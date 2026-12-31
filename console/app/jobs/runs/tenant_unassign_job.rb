module Runs
  # Unassigns a deleting tenant's interface in OPNsense (ACCESS-SEGMENTS part 5, ADR 0021 section 5, "Deleting"), with
  # the OPNsense integration's key and nothing else, between the change that drops its rules and the one that removes
  # its VLAN device: takes it out of Kea's interfaces, then clears the assignment's lock, deletes it and applies
  # (Integrations::Opnsense#kea_stop!, #unassign!). Only an interface described t_<tenant> and on a VLAN device is ever
  # touched. One already gone, or never assigned (a fallback cancelled before the owner's hand step), is fine.
  #
  # step unassign is the worker's try. If OPNsense refuses (a key without Interfaces: Assignments), the tenant's note
  # says what to undo by hand, and step verify checks the owner's hand step with reads: no assignment described
  # t_<tenant>, else (a key that can't read assignments) none in the interfaces overview; and Kea's interface list
  # without the recorded identifier. If the key can read none of it, the tenant keeps waiting with an unchecked note, and
  # only the owner's second confirmation (step confirm) goes on. Either way the tenant's next step, the remove change,
  # is proposed.
  class TenantUnassignJob < RunJob
    job_type "tenant_unassign"
    STEPS = %w[unassign verify confirm].freeze
    # The tenant's note when the hand step couldn't be checked: the card then asks for a second confirmation.
    UNCHECKED = "Unchecked:".freeze
    parameter :tenant, :tenant
    parameter :step, :choice, in: STEPS
    parameter :rail, :choice, in: Tenants::POSTURES, optional: true # the one that is dropped (RailDrop), of a tenant that stays
    # One OPNsense interface run at a time, with Runs::TenantAssignJob (the same group and key).
    limits_concurrency to: 1, key: ->(_run_id) { "opnsense_assign" }, group: "opnsense", duration: 30.minutes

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
      tenant = Tenant.current.networked.find_by(key: run.root)
      drop = RailDrop.new(tenant:, rail: tenant.rail_for(run.parameters["rail"])) if tenant && run.parameters["rail"]
      waits = drop ? drop.rail&.dropping? && drop.next_step == :unassign : tenant&.state == "deleting" && tenant.deletion_step == :unassign
      raise Runs::Failure.new("refused", "#{Tenants::Roots.label(run.root)} has no tenant waiting for its interface to be unassigned") unless waits

      @client = Integrations::Opnsense.new(settings: @integration.settings, credential: @credential, beat: -> { run.beat! })
      step, gone = run.parameters.fetch("step"), []
      # The hand step was one rail's, the first that is left; the worker tries the others.
      while (rail = (drop ? [ tenant.rail_for(drop.rail.posture) ] : tenant.all_rails).find { _1.unassigned_at.nil? })
        name = rail.interface_name
        case step
        when "verify" then verify(tenant, rail, name, log)
        when "confirm" then confirm(tenant, name, log)
        else unassign(tenant, rail, name, log)
        end
        tenant.unassigned!(rail)
        gone << name
        step = "unassign"
      end
      # A volume left in it keeps its root's state from being empty: Continue deleting goes on once it is gone.
      if !drop && (why = TenantDeletion.new(tenant:).volumes_refusal)
        run.update_columns(summary: "#{gone.to_sentence} #{gone.one? ? 'is' : 'are'} unassigned. #{why}")
        return log.console(run.summary)
      end

      Tenant.transaction do
        change = drop ? RailDrop.new(tenant:, rail: tenant.rail_for(drop.rail.posture)).advance!(actor: run.starter) : tenant.advance_deletion!(actor: run.starter)
        summary = "#{gone.to_sentence} #{gone.one? ? 'is' : 'are'} unassigned; change ##{change.id} removes #{gone.one? ? 'its VLAN device and port group' : 'their VLAN devices and port groups'}."
        run.update_columns(summary:)
        log.console(summary)
      end
    rescue Integrations::Opnsense::Unavailable, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{log.mask(e.message)}: nothing more was unassigned by this run; try it again from the tenant's page")
    end

    private

    def unassign(tenant, rail, name, log)
      log.console(@client.kea_stop!(name:) ? "Took #{name} out of Kea's interfaces." : "No interface is described #{name}: nothing for Kea to stop serving.")
      log.console(@client.unassign!(name:) ? "Unassigned #{name} and applied it." : "#{name} wasn't assigned: nothing to unassign.")
    rescue Integrations::Opnsense::Refused => e
      message = log.mask(e.message)
      tenant.write_rail!(rail, note: "#{message}. Unassign #{name} by hand: in OPNsense, take it out of Services, Kea DHCPv4's interfaces, then in Interfaces, " \
                           "Assignments, clear its lock and delete it. Then confirm it on the tenant's page.")
      raise Runs::Failure.new("refused", "#{message}: unassign #{name} by hand as the tenant's page shows, then confirm it there")
    end

    # The owner's hand step, checked with reads. What can't be read leaves the tenant waiting for a second confirmation.
    def verify(tenant, rail, name, log)
      unread = []
      begin
        found = @client.assignment(name)
        raise Runs::Failure.new("refused", "#{name} is still assigned as #{found.identifier}: unassign it in OPNsense first") if found

        log.console("OPNsense lists no assignment described #{name}.")
      rescue Integrations::Opnsense::Forbidden
        begin
          raise Runs::Failure.new("refused", "OPNsense's interfaces overview still lists #{name}: unassign it in OPNsense first") if @client.overview_lists?(name)

          log.console("OPNsense's interfaces overview lists no interface described #{name}.")
        rescue Integrations::Opnsense::Forbidden
          unread << "its assignments or interfaces"
        end
      end
      kea(rail, name, log, unread)
      return if unread.empty?

      tenant.write_rail!(rail, note: "#{UNCHECKED} OPNsense's key can't read #{unread.to_sentence}, so the console couldn't check that #{name} is unassigned and out of Kea's interfaces. " \
                           "Check it in OPNsense, then confirm again.")
      raise Runs::Failure.new("refused", "the key can't read #{unread.to_sentence}: check #{name} in OPNsense, then confirm again on the tenant's page")
    end

    def kea(rail, name, log, unread)
      identifier = rail.interface_identifier or return log.console("No identifier was recorded for #{name}: nothing to look for in Kea's interfaces.")
      raise Runs::Failure.new("refused", "Kea still serves #{identifier}: take it out of Services, Kea DHCPv4's interfaces first") if @client.kea_serves?(identifier)

      log.console("Kea's interfaces don't include #{identifier}.")
    rescue Integrations::Opnsense::Forbidden
      unread << "Kea's settings"
    end

    # The owner's second confirmation, after reads that couldn't check the hand step: taken as given, and said so.
    def confirm(tenant, name, log)
      raise Runs::Failure.new("refused", "#{name}'s hand step wasn't left unchecked: confirm it with the check first") unless tenant.note.to_s.start_with?(UNCHECKED)

      log.console("Taking the owner's word that #{name} is unassigned and out of Kea's interfaces: the key couldn't read them to check.")
    end
  end
end
