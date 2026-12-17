# ACCESS-PORTS (owner, 2026-12-16, option A; ADR 0001's exception): the ports a VM exposes live here, not in git. A row
# is written or deleted at once, audited (exposure.added, exposure.removed), and changes no firewall rule: only a tenant's
# rules, in its generated access file, reach OPNsense, and each copies in the ports it targets. Recovered from the
# console database's backup.
#
# And the kind access_migrate: the one change per tenant that moves its VMs' access_<vm>.tf files into its own
# access_tenant_<name>.tf (AccessMigration).
class AddPortExposures < ActiveRecord::Migration[8.1]
  KINDS = %w[request resize retire agent_version services access tenant move tidy revert tenant_root].freeze

  def up
    create_table :port_exposures do |t|
      t.references :instance, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :name, limit: 31, null: false
      t.string :ports, array: true, null: false, default: []
      t.string :protocol, limit: 7, null: false
      t.timestamps
      t.index %i[instance_id name], unique: true
      t.check_constraint "protocol IN ('TCP', 'UDP', 'TCP/UDP')", name: "port_exposures_protocol_known"
      t.check_constraint "cardinality(ports) BETWEEN 1 AND 16", name: "port_exposures_ports_given"
    end
    kinds(KINDS + %w[access_migrate])
  end

  def down
    execute("DELETE FROM change_requests WHERE kind = 'access_migrate'")
    kinds(KINDS)
    drop_table :port_exposures
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
