# One network of a tenant (TENANT-RAILS, ADR 0026): a posture, a VLAN, a /28, a port group, an OPNsense interface and an
# alias. A tenant has at most one of each posture.
#
# Its key is what the tenants file, and so Terraform's state, call it, and never changes:
# - a rail made before tenants could have several has its tenant's name: payments, with t_payments and opw_t_payments;
# - any other has the posture too: payments/public, with t_payments_public and an alias made for it.
#
# Every tenant has the one rail of its own columns today, and those columns are what counts (Tenant#rail), not its row
# here: while a deploy replaces the console, the version before this one still writes them alone. A row follows its
# tenant's columns when the tenant is saved, and whatever the old version wrote is filled in within a minute (fill_in!).
class TenantRail < ApplicationRecord
  POSTURE = "(?:public|protected|private)".freeze
  KEY = %r{\A[a-z][a-z0-9-]{0,23}(?:/#{POSTURE})?\z}
  OBJECT = /\A(?:module\.tenant|vsphere_host_port_group\.tenant)\["(?<key>[^"]+)"\]/ # its address in a plan
  # The tenant's own columns that say what its rail is.
  COLUMNS = %w[key posture vlan_id subnet state vlan_device interface_identifier].freeze

  belongs_to :tenant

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

  # The rows of tenants that have none, or whose columns say something else since. only: one tenant's id. Returns how many.
  def self.fill_in!(only: nil)
    said = COLUMNS.join(", ")
    connection.exec_update(sanitize_sql([ <<~SQL, { only: } ]))
      INSERT INTO tenant_rails (tenant_id, #{said}, created_at, updated_at)
      SELECT id, #{said}, now(), now() FROM tenants WHERE NOT legacy #{'AND id = :only' if only}
      ON CONFLICT (key) DO UPDATE SET #{(COLUMNS - [ 'key' ]).map { "#{_1} = excluded.#{_1}" }.join(', ')}, updated_at = now()
      WHERE (#{COLUMNS.map { "tenant_rails.#{_1}" }.join(', ')}) IS DISTINCT FROM (#{COLUMNS.map { "excluded.#{_1}" }.join(', ')})
    SQL
  end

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
