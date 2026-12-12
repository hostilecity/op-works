module Runs
  # Assigns a tenant's interface in OPNsense once its first change is applied (ACCESS-SEGMENTS, ADR 0021 section 5, "How
  # it runs"), with the OPNsense integration's key and nothing else: finds the VLAN device the network project made, by
  # its posture's parent and the tenant's VLAN ID; assigns it as the merged tenants file declares it (described
  # t_<project>, the gateway address on its /28); adds it to Kea's interfaces; records the device and identifier on the
  # tenant; and proposes change 2, the tenants file with its interface set. An action the merged commit asks for, like an
  # apply, never one of its own: it touches only the tenant's own interface (Integrations::Opnsense refuses any other).
  #
  # step verify is the fallback's second half: OPNsense refused the assignment (an older firewall, or the key lacks the
  # privilege), the owner made it by hand as the tenant's page shows, and this checks it over the API before going on.
  #
  # A retried run converges: an assignment already made as asked is applied again and kept, and change 2 is proposed
  # once. One run at a time across tenants, so a check and the write after it never race.
  class TenantAssignJob < RunJob
    job_type "tenant_assign"
    parameter :project, :project
    parameter :step, :choice, in: Tenant::ASSIGN_STEPS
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
      step = run.parameters.fetch("step")
      raise Runs::Failure.new("refused", "#{run.project} has no tenant waiting for its interface") unless tenant&.change_request&.applied? && !tenant.ready?
      raise Runs::Failure.new("refused", "#{tenant.project}'s interface isn't waiting for a check: OPNsense didn't refuse it") if step == "verify" && tenant.state != "awaiting_assignment"

      device, identifier = assign(tenant, step, run, log)
      tenant.assigned!(device:, identifier:)
      log.console("#{tenant.interface_name} is #{identifier} on #{device}, with #{tenant.gateway_cidr}, and Kea serves it.")
      change = tenant.propose_assigned!(actor: run.starter)
      summary = "Assigned #{tenant.interface_name} as #{identifier}; change ##{change.id} adds its DHCP, alias and rules."
      run.update_columns(summary:)
      log.console(summary)
    end

    private

    # [device, identifier], or a failure: OPNsense's refusal leaves the tenant waiting for the owner; an error that may
    # pass leaves it as it was, to try again.
    def assign(tenant, step, run, log)
      client = Integrations::Opnsense.new(settings: @integration.settings, credential: @credential, beat: -> { run.beat! })
      posture = Tenants.posture_for(tenant.posture)
      device = client.vlan_device(parent: posture.parent, tag: tenant.vlan_id)
      unless device
        raise Runs::Failure.new("error", "OPNsense has no VLAN device on #{posture.parent} tagged #{tenant.vlan_id}: apply change ##{tenant.change_request_id} again (Plan again) " \
                                         "before the interface can be assigned")
      end

      tenant.update!(vlan_device: device)
      log.console("Found #{tenant.interface_name}'s VLAN device: #{device} on #{posture.parent}, tag #{tenant.vlan_id}.")
      identifier = step == "verify" ? verified(client, tenant, device) : client.assign!(device:, name: tenant.interface_name, cidr: tenant.gateway_cidr)
      client.kea_serve!(name: tenant.interface_name)
      [ device, identifier ]
    rescue Integrations::Opnsense::Refused => e
      tenant.await_assignment!(e.message)
      raise Runs::Failure.new("refused", "#{log.mask(e.message)}. #{tenant.interface_name} waits to be assigned by hand: the tenant's page shows how, then checks it")
    rescue Integrations::Opnsense::Unavailable, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{log.mask(e.message)}: nothing was assigned by this run; try it again from the tenant's page")
    end

    # The owner's assignment, as OPNsense lists it: its identifier, or a refusal naming what differs, which the tenant
    # keeps as its note and stays waiting.
    def verified(client, tenant, device)
      ok, found = client.verify(device:, name: tenant.interface_name, cidr: tenant.gateway_cidr)
      ok ? found : raise(Integrations::Opnsense::Refused, "#{tenant.interface_name} isn't assigned as asked: #{found}")
    end
  end
end
