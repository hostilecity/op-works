# Expose a port on a VM, or stop exposing one (ACCESS-PORTS, FR-6.2; mockups access-v4-expose.html,
# access-v4-vm-states.html): saved at once in the console's database (PortExposure, ADR 0001's exception), audited, with
# no approval and no firewall change, since only a tenant's rules reach the firewall (TenantAccessRequest). A port a
# rule targets, on main or in an open change, can't be removed: the refusal names the rules. A VM on a legacy /24 is
# read-only (owner, 2026-12-16).
#
# Where another rail is in front of the instance's (RailOpenings, ADR 0026 section 5), exposing opens the port to it and removing
# closes it: each is then a change of the tenant's rules with an approval, and the port is exposed, or isn't any more, once
# that is applied (exposure_applied!).
#
# operation: expose (a preset, or name, ports such as 443 or 8000-8010, and protocol) or remove (name).
class ExposeRequest
  include ActiveModel::Model

  # What the dialog offers (owner, 2026-12-16: HTTPS, SSH and Custom only): key, label, port, protocol. A preset is exposed under
  # its key, whatever else was typed: only Custom takes that.
  PRESETS = [ [ "https", "HTTPS", "443", "TCP" ], [ "ssh", "SSH", "22", "TCP" ], [ "custom", "Custom", nil, nil ] ].freeze

  attr_reader :instance, :operation, :params

  validate :changeable
  validate :fits, if: -> { errors.none? }

  def initialize(instance:, operation: nil, params: {})
    @instance = instance
    @operation = operation.to_s
    @params = params.to_h.stringify_keys
    return unless preset

    name, _, ports, protocol = preset
    @params.merge!("name" => name, "ports" => ports, "protocol" => protocol)
  end

  # The preset it is for, or nil for Custom.
  def preset = (PRESETS.find { |key, _, port| port && key == params["preset"].to_s } if operation == "expose")

  # Its tenant, a new one, when main has it there; nil on a legacy /24.
  def tenant = (defined?(@tenant) ? @tenant : (@tenant = Tenant.placed?(instance) ? Tenant.by_key(instance.tenant)&.network_tenant : nil))

  # Why its ports can't change here at all, or nil.
  def refusal
    return "#{instance.name} was retired." if instance.removed_at
    return "#{instance.name} is on a legacy /24: read-only." unless tenant
    return unless tenant.several_rails?
    return "The console doesn't know yet which rail #{instance.name} is on. Refresh it first." unless rail

    # Its approval lists what is exposed, as it was when it was opened.
    coming = tenant.stuck_rails.filter_map(&:assign_change_request).find(&:pending?) and return "Change ##{coming.id} makes a rail of #{tenant.name}'s ready: expose ports once it's done."
    # And a rail in front that may yet stay, when its drop is rejected, would miss what is exposed meanwhile.
    going = tenant.dropping_rails.filter_map(&:drop_change_request).find { _1.pending? && _1.tenant_step == "drop" } and return "Change ##{going.id} drops a rail of #{tenant.name}'s: expose ports once it's done."
    (TenantAccessRequest.new(tenant:).own_rules_refusal if front)
  end

  def rail = tenant&.rail_of(instance)

  # The rail whose instances reach what this one exposes, or nil: then exposing opens nothing by itself.
  def front = tenant && RailOpenings.new(tenant).front_of(rail)

  # Whether the operation is a change to approve.
  def needs_approval? = operation == "remove" ? openings.any? : front.present?

  # The open change that exposes or closes a port here, or nil.
  def self.pending(tenant, instance) = tenant && TenantAccessRequest.held(tenant.key).change&.then { |change| change if change.exposure.to_h["vm"] == instance.name }

  # What its port has open on main.
  def openings = Array(ChangeRequest.tenant_access_state(tenant.key).to_h["openings"]).select { _1.values_at("vm", "port") == [ instance.name, params["name"].to_s ] }

  def exposure = (@exposure ||= instance.port_exposures.find_by(name: params["name"].to_s))

  # The rules that target a port, on main or in an open change of its tenant's file, or in the VM's own access file.
  def rules_using(name)
    return [] unless tenant

    TenantAccessRequest.rules_using(tenant.key, instance.name, name.to_s)
  end

  # The VM's own access file still on main (before its tenant's migration, AccessMigration) granting on that port.
  def own_file_using?(name) = ChangeRequest.access_states[instance.name].any? { |s| s["grants"].to_a.any? { _1["exposure"] == name.to_s } }

  def submit!(actor:)
    return nil unless valid?
    return RequestLock.hold(self) { propose!(actor) } if needs_approval?

    PortExposure.transaction do
      if operation == "expose"
        @exposure = instance.port_exposures.create!(name: params["name"].to_s.strip, ports: PortExposure.parse_ports(params["ports"]), protocol: params["protocol"].to_s)
        Audit.record(actor:, action: Audit::Actions::EXPOSURE_ADDED, target: @exposure, changes: { "name" => @exposure.name, "ports" => @exposure.label })
      else
        exposure.destroy!
        Audit.record(actor:, action: Audit::Actions::EXPOSURE_REMOVED, target: exposure, changes: { "name" => exposure.name, "ports" => exposure.label })
      end
      @exposure
    end
  rescue ActiveRecord::RecordNotUnique
    errors.add(:base, "#{params['name']} was exposed on #{instance.name} just now.")
    nil
  end

  # A change's port is exposed, or isn't any more: its rules are applied (Runs::ApplyJob, Runs::ReachWork). The same when it is applied again.
  def self.exposure_applied!(change, said = change.exposure)
    instance = Instance.current.find_by(id: said["instance"]) or return
    held = instance.port_exposures.find_by(name: said["name"])
    if said["operation"] == "expose"
      return if held

      held = instance.port_exposures.create!(said.slice("name", "ports", "protocol"))
      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::EXPOSURE_ADDED, target: held, changes: { "name" => held.name, "ports" => held.label, "change" => change.id })
    elsif held
      held.destroy!
      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::EXPOSURE_REMOVED, target: held, changes: { "name" => held.name, "ports" => held.label, "change" => change.id })
    end
  end

  def conflict_message = "Another change for #{tenant.name}'s rules was opened just now: open it from Activity, or try again."

  private

  def propose!(actor)
    rules = TenantAccessRequest.new(tenant:)
    if operation == "expose"
      port = candidate
      file = rules.opening([ RailOpenings.new(tenant).opening(front, rail, instance, port) ])
      state = file["tenant_access"]["state"]
      opens = state["openings"].select { _1.values_at("vm", "port") == [ instance.name, port.name ] }
    else
      port, opens = exposure, openings
      file = rules.closing(opens.pluck("id"))
    end
    ChangeRequest.propose!(root: Tenants::Roots::NETWORK, title: "#{operation == 'expose' ? 'Expose' : 'Stop exposing'} #{port.name} on #{instance.name}", kind: "access", files: [ file ], actor:,
                           exposure: { "operation" => operation, "instance" => instance.id, "vm" => instance.name, "host" => instance.dns_name, **port.slice("name", "ports", "protocol"), "opens" => opens.map { _1.slice("id", "from") } },
                           audit: { "operation" => operation, "tenant" => tenant.key, "instance" => instance.name })
  rescue ArgumentError => e
    errors.add(:base, "#{e.message.upcase_first}.")
    nil
  end

  def reset_checks
    @exposure = nil
    remove_instance_variable(:@tenant) if defined?(@tenant)
    instance.reload
  end

  def candidate = PortExposure.new(instance:, name: params["name"].to_s.strip, ports: PortExposure.parse_ports(params["ports"]), protocol: params["protocol"].to_s)

  def changeable
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def fits
    case operation
    when "expose"
      port = candidate
      if preset && instance.port_exposures.exists?(name: port.name)
        return errors.add(:base, "#{instance.name} exposes something as #{port.name} already. Choose Custom and give it another name.")
      end

      port.validate
      port.errors.full_messages.each { errors.add(:base, _1) }
      errors.add(:base, "#{instance.name} has no DNS record yet: expose it once it has one.") if front && instance.dns_name.blank?
    when "remove"
      return errors.add(:base, "#{instance.name} doesn't expose #{params['name'].presence || 'that'}.") unless exposure

      using = rules_using(exposure.name)
      if using.any?
        words = using.map { "#{TenantAccessRequest.source_label(_1)}'s rule" }
        errors.add(:base, "#{words.to_sentence.upcase_first} #{using.one? ? 'uses' : 'use'} this port. Remove it from the #{using.one? ? 'rule' : 'rules'} first.")
      elsif own_file_using?(exposure.name)
        errors.add(:base, "#{instance.name}'s own access file still uses #{exposure.name}: move its tenant's rules into the tenant's file first.")
      elsif exposure.ports.include?(PostgresUse::PORT) && PostgresUse.new(instance:).now?
        errors.add(:base, "Apps on other instances use PostgreSQL through it. Change that on its PostgreSQL tab.")
      end
    else errors.add(:base, "Choose what to change.")
    end
  end
end
