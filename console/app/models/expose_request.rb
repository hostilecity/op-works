# Expose a port on a VM, or stop exposing one (ACCESS-PORTS, FR-6.2; mockups access-v4-expose.html,
# access-v4-vm-states.html): saved at once in the console's database (PortExposure, ADR 0001's exception), audited, with
# no approval and no firewall change, since only a tenant's rules reach the firewall (TenantAccessRequest). A port a
# rule targets, on main or in an open change, can't be removed: the refusal names the rules. A VM on a legacy /24 is
# read-only (owner, 2026-12-16).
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

    nil
  end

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

  private

  def changeable
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def fits
    case operation
    when "expose"
      candidate = PortExposure.new(instance:, name: params["name"].to_s.strip, ports: PortExposure.parse_ports(params["ports"]), protocol: params["protocol"].to_s)
      if preset && instance.port_exposures.exists?(name: candidate.name)
        return errors.add(:base, "#{instance.name} exposes something as #{candidate.name} already. Choose Custom and give it another name.")
      end

      candidate.validate
      candidate.errors.full_messages.each { errors.add(:base, _1) }
    when "remove"
      return errors.add(:base, "#{instance.name} doesn't expose #{params['name'].presence || 'that'}.") unless exposure

      using = rules_using(exposure.name)
      if using.any?
        words = using.map { "#{TenantAccessRequest.source_label(_1)}'s rule" }
        errors.add(:base, "#{words.to_sentence.upcase_first} #{using.one? ? 'uses' : 'use'} this port. Remove it from the #{using.one? ? 'rule' : 'rules'} first.")
      elsif own_file_using?(exposure.name)
        errors.add(:base, "#{instance.name}'s own access file still uses #{exposure.name}: move its tenant's rules into the tenant's file first.")
      end
    else errors.add(:base, "Choose what to change.")
    end
  end
end
