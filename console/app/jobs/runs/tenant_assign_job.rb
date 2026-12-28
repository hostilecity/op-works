module Runs
  # Assigns a tenant's interface in OPNsense once its first change is applied (ACCESS-SEGMENTS, ADR 0021 section 5, "How
  # it runs"), with the OPNsense integration's key and nothing else: finds the VLAN device the network project made, by
  # its posture's parent and the tenant's VLAN ID; assigns it as the merged tenants file declares it (described
  # t_<tenant>, the gateway address on its /28); adds it to Kea's interfaces; records the device and identifier on the
  # tenant; and proposes change 2, the tenants file with its interface set. An action the merged commit asks for, like an
  # apply, never one of its own: it touches only the tenant's own interface (Integrations::Opnsense refuses any other).
  #
  # step assign is the first try, and Try again (after an error, or once the owner has granted the key's privilege).
  # step verify is the fallback's second half: OPNsense refused (a key without Interfaces: Assignments, or a firewall
  # older than 26.7), so the owner assigned the interface and added it to Kea's interfaces by hand, as the tenant's page
  # shows, and entered the identifier OPNsense gave it (interface). The worker checks it with a read the key can make:
  # the assignment, else the interfaces overview; if it can read neither, it takes the owner's identifier as entered and
  # the tenant's note says it wasn't checked. It never writes to OPNsense on this path.
  #
  # A retried run converges: an assignment already made as asked is applied again and kept, and change 2 is proposed
  # once. One run at a time across tenants, so a check and the write after it never race.
  #
  # A tenant with several rails (ADR 0026) has them assigned one after another. One that OPNsense refuses waits for the hand
  # step, and the others go on: change 2 has theirs, and the run fails only when none was assigned.
  class TenantAssignJob < RunJob
    job_type "tenant_assign"
    parameter :tenant, :tenant
    parameter :step, :choice, in: Tenant::ASSIGN_STEPS
    parameter :interface, :identifier, optional: true # verify: the owner's optN
    parameter :rail, :choice, in: Tenants::POSTURES, optional: true # of a tenant with several (ADR 0026): this one alone
    validate_parameters do |values|
      if values["step"] == "verify" && !Generated::TenantsFile::INTERFACE.match?(values["interface"].to_s)
        { "interface" => "must be the identifier OPNsense gave the interface, such as opt9" }
      end
    end
    # One OPNsense interface run at a time, with Runs::TenantUnassignJob: one group, since solid_queue otherwise prefixes
    # the key with the job's class (review of #232).
    limits_concurrency to: 1, key: ->(_run_id) { "opnsense_assign" }, group: "opnsense", duration: 30.minutes

    # The VLAN device may not be listed at once after the network project's apply: looked for again after each pause.
    DEVICE_WAITS = [ 10.seconds, 30.seconds, 60.seconds ].freeze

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
      step = run.parameters.fetch("step")
      unless tenant&.change_request&.applied? && tenant.all_rails.any? { %w[creating awaiting_assignment].include?(_1.state) }
        raise Runs::Failure.new("refused", "#{Tenants::Roots.label(run.root)} has no tenant waiting for its interface")
      end
      raise Runs::Failure.new("refused", "#{tenant.name}'s interface isn't waiting for a check: OPNsense didn't refuse it") if step == "verify" && rails_of(tenant, run).none? { _1.state == "awaiting_assignment" }

      @client = Integrations::Opnsense.new(settings: @integration.settings, credential: @credential, beat: -> { run.beat! })
      done = assign_each(tenant, rails_of(tenant, run), log) do |rail|
        device, identifier, note = step == "verify" ? verify(tenant, rail, run.parameters.fetch("interface"), log) : assign(tenant, rail, log)
        tenant.assigned!(device:, identifier:, note:, rail:)
        log.console(note || "#{rail.interface_name} is #{identifier} on #{device}, with #{rail.gateway_cidr}, and Kea serves it.")
        "#{rail.interface_name} as #{identifier}"
      end
      change = tenant.propose_assigned!(actor: run.starter)
      summary = "Assigned #{done.to_sentence}; change ##{change.id} adds #{done.one? ? 'its' : 'their'} DHCP, #{done.one? ? 'alias' : 'aliases'} and rules."
      summary += " #{@waiting.map(&:interface_name).to_sentence} #{@waiting.one? ? 'waits' : 'wait'} for you, on the tenant's page." if @waiting.any?
      run.update_columns(summary:)
      log.console(summary)
    rescue Integrations::Opnsense::Unavailable, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{log.mask(e.message)}: nothing was assigned by this run; try it again from the tenant's page")
    end

    private

    # The rails this run is for: the one asked for, or each without an interface; one that has it goes on to its rules.
    def rails_of(tenant, run)
      return [ tenant.rail ] unless tenant.several_rails?
      return [ tenant.rail_for(run.parameters["rail"]) ] if run.parameters["rail"]

      tenant.all_rails.reject(&:ready?)
    end

    # A rail whose VLAN device OPNsense doesn't list: tried again later, and no reason to stop at for the others.
    class NoDevice < Runs::Failure; end

    # What the block says of each rail that was assigned. One that OPNsense refuses, or has no device for, waits by itself,
    # unless they all do.
    def assign_each(tenant, rails, log)
      @waiting, refused = [], nil
      done = rails.filter_map do |rail|
        yield rail
      rescue Runs::Failure => e
        raise unless (e.reason == "refused" || e.is_a?(NoDevice)) && rails.many?

        log.console("#{e.message}.")
        @waiting << rail
        refused = e
        nil
      end
      done.any? ? done : raise(refused)
    end

    # [device, identifier, nil]. OPNsense's refusal to assign leaves the tenant waiting for the owner's hand step; one
    # to add the assigned interface to Kea leaves it waiting for that step alone.
    def assign(tenant, rail, log)
      device = find_device(tenant, rail, log)
      begin
        identifier = @client.assign!(device:, name: rail.interface_name, cidr: rail.gateway_cidr)
      rescue Integrations::Opnsense::Refused => e
        refused!(tenant, rail, log, e, "#{rail.interface_name} waits to be assigned by hand: the tenant's page shows how, then checks it")
      end
      begin
        @client.kea_serve!(name: rail.interface_name)
      rescue Integrations::Opnsense::Refused => e
        refused!(tenant, rail, log, e, "#{rail.interface_name} is assigned as #{identifier}, but isn't in Kea's interfaces yet: add it there by hand as the tenant's page shows, " \
                                 "then confirm #{identifier}")
      end
      [ device, identifier, nil ]
    end

    # The device, looked for again after each of DEVICE_WAITS. Not found, the run fails as an error the owner can retry:
    # the network project's apply made it, and OPNsense lists it under Interfaces, Devices, VLAN.
    def find_device(tenant, rail, log)
      posture = Tenants.posture_for(rail.posture)
      waits = self.class::DEVICE_WAITS.dup
      loop do
        device = @client.vlan_device(parent: posture.parent, tag: rail.vlan_id)
        if device
          tenant.write_rail!(rail, vlan_device: device)
          log.console("Found #{rail.interface_name}'s VLAN device: #{device} on #{posture.parent}, tag #{rail.vlan_id}.")
          return device
        end
        break if waits.empty?

        log.console("OPNsense lists no VLAN device on #{posture.parent} tagged #{rail.vlan_id} yet; looking again in #{waits.first.inspect}.")
        pause(waits.shift)
      end
      log.console("OPNsense's VLAN rows had the keys #{@client.vlan_keys.join(', ').presence || '(none)'}; the console reads " \
                  "#{Integrations::Opnsense::VLAN_FIELDS.values.join(', ')}.")
      raise NoDevice.new("error", "OPNsense lists no VLAN device on #{posture.parent} tagged #{rail.vlan_id}: check Interfaces, Devices, VLAN in OPNsense. If it's " \
                                       "missing, apply the network project (tf-config/bin/tf network apply), then Try again from the tenant's page")
    rescue Integrations::Opnsense::Refused => e
      refused!(tenant, rail, log, e, "#{rail.interface_name} waits to be assigned by hand: the tenant's page shows how, then checks it")
    end

    # The owner's hand step, checked with what the key can read; never a write. [device, identifier, note].
    def verify(tenant, rail, identifier, log)
      ok, differs = begin
        assigned_as(rail, identifier)
      rescue Integrations::Opnsense::Forbidden
        overview(rail, identifier, log)
      end
      return [ rail.vlan_device, identifier, @unchecked ] if ok

      tenant.await_assignment!("#{rail.interface_name} isn't assigned as asked: #{differs}.", rail:)
      raise Runs::Failure.new("refused", "#{rail.interface_name} isn't assigned as asked: #{differs}")
    end

    # [ok, what differs], from OPNsense's assignments.
    def assigned_as(rail, identifier)
      found = @client.assignment(rail.interface_name) or return [ false, "no interface is described #{rail.interface_name}" ]
      differs = [ ("it's #{found.identifier}, not #{identifier}" if found.identifier != identifier),
                  ("its address is #{found.cidr.presence || 'unset'}, not #{rail.gateway_cidr}" if found.cidr != rail.gateway_cidr) ].compact
      [ differs.empty?, differs.to_sentence ]
    end

    # Through the interfaces overview, when the key can't read assignments; if it can't read that either, the owner's
    # identifier is taken as entered, and the note says so.
    def overview(rail, identifier, log)
      @client.check_overview(identifier:, name: rail.interface_name, cidr: rail.gateway_cidr)
    rescue Integrations::Opnsense::Forbidden => e
      log.console("OPNsense's key can't read the interface to check it (#{log.mask(e.message)}): taking #{identifier} as entered.")
      @unchecked = "#{identifier} as entered by hand: the key couldn't read OPNsense's interfaces to check it, or that Kea serves it."
      [ true, nil ]
    end

    def refused!(tenant, rail, log, error, next_step)
      message = log.mask(error.message)
      tenant.await_assignment!(message, rail:)
      raise Runs::Failure.new("refused", "#{message}. #{next_step}")
    end

    def pause(seconds) = sleep(seconds)
  end
end
