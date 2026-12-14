# A new tenant's own root (TENANT-CREATE, ADR 0023 point 3): the change that writes it on its own (Write its root, for a
# tenant made before TENANT-CREATE), and what the worker last found in its state when its deletion's last change was
# proposed and again before its merge (terraform state pull, under the root's lock, counting managed
# resources): how many resources, and when. A deletion is refused while
# the state holds any.
class AddTenantRootChange < ActiveRecord::Migration[8.1]
  def change
    add_reference :tenants, :root_change_request, foreign_key: { to_table: :change_requests, on_delete: :nullify }
    add_column :tenants, :root_resources, :integer
    add_column :tenants, :root_checked_at, :datetime
  end
end
