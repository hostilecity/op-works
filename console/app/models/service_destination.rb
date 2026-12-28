# Something a service must reach out of its tenant (SERVICE-REACH, FR-4.1, FR-6.5), from its catalog entry's reach list:
# what it is and why, the hosts, the port, and the OPNsense aliases that count for it, the first being the one to suggest.
#
#   reach:
#     - to: Docker Hub
#       why: To find the image
#       hosts: [registry-1.docker.io, auth.docker.io]
#       port: 443
#       aliases: [Docker_Hub]
#
# protocol: TCP unless it says otherwise. to, hosts and aliases may each be by image family ({ debian13: ..., ubuntu2604: ... }).
# when: only with these values of the service's own inputs ({ method: pgbackrest }). optional: not needed to install it, so it
# isn't ticked. instance: fleet_cmdb, in place of hosts and aliases: another service of this homelab, which an instance here may be.
class ServiceDestination < Data.define(:to, :why, :hosts, :port, :protocol, :aliases, :optional, :conditions, :instance)
  FIELDS = %w[to why hosts port protocol aliases optional when instance].freeze
  INSTANCES = %w[fleet_cmdb].freeze
  HOST = /\A(?=.{1,253}\z)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/

  # One entry of a role's list, checked. Raises ArgumentError with what is wrong.
  def self.parse(data, inputs:, platforms:)
    raise ArgumentError, "must be a mapping" unless data.is_a?(Hash)
    raise ArgumentError, "has unknown fields #{(data.keys - FIELDS).join(', ')}" if (data.keys - FIELDS).any?

    port, protocol, instance = data["port"].to_s, data.fetch("protocol", "TCP"), data["instance"]
    raise ArgumentError, "needs a port" unless Generated::TenantAccessFile.port?(port)
    raise ArgumentError, "needs a protocol: #{Generated::AccessFile::PROTOCOLS.join(', ')}" unless Generated::AccessFile::PROTOCOLS.include?(protocol)
    raise ArgumentError, "is to #{INSTANCES.join(' or ')}, or to hosts by aliases" unless instance ? INSTANCES.include?(instance) && !data.key?("hosts") && !data.key?("aliases") : true

    each = ->(field, &fits) { by_family(field, data[field], platforms, &fits) }
    new(to: each.("to") { line?(_1, 40) }, why: each.("why") { line?(_1, 80) }, port:, protocol:, instance:,
        hosts: instance ? {} : each.("hosts") { list?(_1, HOST) }, aliases: instance ? {} : each.("aliases") { list?(_1, Generated::AccessFile::ALIAS) },
        optional: data["optional"] == true, conditions: conditions(data.fetch("when", {}), inputs))
  end

  # A value of each family the role installs on, given once for them all or by family.
  def self.by_family(field, value, platforms)
    each = value.is_a?(Hash) ? value : platforms.index_with(value)
    raise ArgumentError, "needs #{field}, for each system it installs on" unless each.keys.sort == platforms.sort && each.values.all? { yield _1 }

    each
  end
  private_class_method :by_family

  def self.conditions(given, inputs)
    raise ArgumentError, "is when a choice of its own is made" unless given.is_a?(Hash) && given.all? { |input, value| inputs.dig(input, "type") == "choice" && inputs.dig(input, "choices").include?(value) }

    given
  end
  private_class_method :conditions

  def self.line?(value, length) = value.is_a?(String) && value.strip.length.between?(1, length) && value.lines.one?

  def self.list?(value, pattern) = value.is_a?(Array) && value.any? && value.all? { _1.is_a?(String) && pattern.match?(_1) } && value.uniq.size == value.size

  # Whether the service needs it with these inputs.
  def needed?(inputs) = conditions.all? { |input, value| inputs.to_h[input] == value }

  # Its words, hosts or aliases for an instance of the family; the first the role lists while that isn't known.
  %i[to why hosts aliases].each { |field| define_method(:"#{field}_for") { |family| public_send(field).then { |each| each.fetch(family) { each.values.first } } || [] } }
end
