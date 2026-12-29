# A rail added to a tenant, or dropped from it (RAILS-ADD-DROP, ADR 0026 section 8): the change that makes it, and the one its
# drop is on now. Null for a rail its tenant was made with.
class AddAndDropRails < ActiveRecord::Migration[8.1]
  def change
    change_table :tenant_rails, bulk: true do |t|
      t.references :change_request, foreign_key: { on_delete: :nullify }
      t.references :drop_change_request, foreign_key: { to_table: :change_requests, on_delete: :nullify }
    end
  end
end
