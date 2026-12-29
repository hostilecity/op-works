# One network of a tenant (TENANT-RAILS, ADR 0026): a posture, a VLAN, a /28, a port group, an OPNsense interface and an
# alias. A tenant has at most one of each posture.
#
# Its key is what the tenants file, and so Terraform's state, call it, and never changes:
# - a rail made before tenants could have several has its tenant's name: payments, with t_payments and opw_t_payments;
# - any other has the posture too: payments/public, with t_payments_public and an alias made for it.
#
# A tenant from before that has the one rail of its own columns, and those are what counts (Tenant#rail), not its row here.
# The row follows them when the tenant is saved, and is filled in within a minute if something else wrote them (fill_in!).
# A tenant made since has rails of its own (Tenant#railed): these rows are what counts, each with how far it is, and the
# tenant's columns follow one of them (Tenant#write_rail!, the one way to change either). So has one from before while it has
# more than that one (RailAddition): the rail with its name is still what its files say without naming a rail.
#
# Between two of a tenant's rails only the ports that instances expose are open, one way: Public to Protected to Private
# (FRONT, RailOpenings).
class TenantRail < ApplicationRecord
  POSTURE = "(?:public|protected|private)".freeze
  KEY = %r{\A[a-z][a-z0-9-]{0,23}(?:/#{POSTURE})?\z}
  OBJECT = /\A(?:module\.tenant|vsphere_host_port_group\.tenant)\["(?<key>[^"]+)"\]/ # its address in a plan
  # The tenant's own columns that say what its rail is.
  COLUMNS = %w[key posture vlan_id subnet state vlan_device interface_identifier].freeze

  # What a rail's row says of how far it is, and a tenant's own columns of its one.
  PROGRESS = %w[state vlan_device interface_identifier note unassigned_at assign_change_request_id].freeze
  # The posture whose rail reaches the exposed ports of one of this posture. Public has none in front.
  FRONT = { "protected" => "public", "private" => "protected" }.freeze

  # [front, behind] for each pair of these postures between which exposed ports are open.
  def self.between(postures) = FRONT.map { |behind, front| [ front, behind ] }.select { |pair| (pair - postures).empty? }

  # Several of them in words.
  def self.words(list) = list.to_sentence(last_word_connector: " and ")

  belongs_to :tenant, inverse_of: false
  # The change that adds its rules (Tenant#propose_assigned!).
  belongs_to :assign_change_request, class_name: "ChangeRequest", optional: true
  # The change that added it to a tenant that was there (RailAddition), and the one its drop is on now (RailDrop).
  belongs_to :change_request, optional: true
  belongs_to :drop_change_request, class_name: "ChangeRequest", optional: true

  # Every key that a tenant's rails may have.
  def self.keys_of(tenant) = [ tenant, *Tenants::POSTURES.map { "#{tenant}/#{_1}" } ]

  # Whether an object of a plan, by its address, is one of the tenant's networks' own: the network project's or the host root's.
  def self.object_of?(tenant, address) = keys_of(tenant.to_s).include?(address.to_s[OBJECT, :key])

  # And their interfaces' names (interface_name).
  def self.names_of(tenant) = keys_of(tenant).map { interface_name(_1) }

  def self.interface_name(key) = "t_#{key.tr('-/', '__')}"

  # The tenant's name in a rail's key.
  def self.tenant_of(key) = key.to_s.split("/", 2).first

  # The posture of each rail that is there, by key. One with the tenant's name is what the tenant's columns say.
  def self.postures(keys)
    long, bare = keys.uniq.partition { _1.include?("/") }
    found = bare.empty? ? {} : Tenant.current.networked.where(key: bare).pluck(:key, :posture).to_h
    long.empty? ? found : found.merge(where(key: long).pluck(:key, :posture).to_h)
  end

  # The rail with this key, of a tenant there is, or nil. One with the tenant's name is what the tenant's columns say.
  def self.by_key(key)
    return unless KEY.match?(key.to_s)

    tenant = Tenant.current.networked.find_by(key: tenant_of(key))
    tenant&.all_rails&.find { _1.key == key.to_s }
  end

  # Its words, where a tenant's one rail is just the tenant: "payments", or "payments, public" of several.
  def self.label(key)
    name = tenant_of(key)
    tenant = Tenant.networked.find_by(key: name) if name
    tenant&.several_rails? ? "#{name}, #{tenant.posture_of(key)}" : name.to_s
  end

  # The rows of tenants that have none, or whose columns say something else since. only: one tenant's id. Returns how many.
  def self.fill_in!(only: nil)
    said = COLUMNS.join(", ")
    connection.exec_update(sanitize_sql([ <<~SQL, { only: } ]))
      INSERT INTO tenant_rails (tenant_id, #{said}, created_at, updated_at)
      SELECT id, #{said}, now(), now() FROM tenants WHERE NOT legacy AND NOT railed #{'AND id = :only' if only}
      ON CONFLICT (key) DO UPDATE SET #{(COLUMNS - [ 'key' ]).map { "#{_1} = excluded.#{_1}" }.join(', ')}, updated_at = now()
      WHERE (#{COLUMNS.map { "tenant_rails.#{_1}" }.join(', ')}) IS DISTINCT FROM (#{COLUMNS.map { "excluded.#{_1}" }.join(', ')})
    SQL
  end

  def ready? = state == "ready"

  # An instance left it just now, and OPNsense may still take its old address for it: nothing new goes on it until then (RAILS-MOVE).
  def held? = held_until&.future? || false

  # On its way out: nothing new goes onto it, and no rule is made from it (RailDrop).
  def dropping? = state == "deleting"

  # Its interface is made and its rules aren't yet: its tenant's next change adds them.
  def assigned? = state == "creating" && interface_identifier.present?

  # Still to be assigned, or refused.
  def unassigned? = %w[creating awaiting_assignment].include?(state) && interface_identifier.nil?

  def label = posture.capitalize

  # Whether its key has the posture: any rail but one from before tenants could have several.
  def long_key? = key.include?("/")

  def tenant_name = self.class.tenant_of(key)

  # OPNsense's description for its interface and the ESXi port group's name: unique, since a name can't hold an
  # underscore, and no new tenant's name ends as a posture (Tenant::RESERVED_SUFFIX).
  def interface_name = self.class.interface_name(key)

  # OPNsense's alias of its /28, 31 characters at most.
  def alias_name = long_key? ? Generated::AccessFile.alias_name("rail", tenant_name, posture) : "opw_#{interface_name}"

  def gateway = Tenants.gateway(subnet)

  # The address OPNsense takes on its VLAN, with the prefix, as the assignment sets it.
  def gateway_cidr = "#{gateway}/#{Tenants::SUBNET_PREFIX}"

  def pool_range = Tenants.pool_range(subnet)

  def cidr = Tenants.cidr(subnet, subnet.prefix)
end
