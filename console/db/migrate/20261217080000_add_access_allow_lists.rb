# CLOUDFLARE-ACCESS-SERVICE (FR-6.9, ADR 0025): Cloudflare Access allow lists, console-wide. Their email addresses live
# only here (ADR 0001's third exception): git names a list, never its addresses, and the worker passes them to Terraform
# as a sensitive variable at plan and apply. A list's addresses change only once a save's applies all succeeded.
#
# And two kinds of change: access_control, which writes or deletes an instance's access_control_<vm>.tf, and
# access_list, a list's save, with no file and no pull request, whose plans are of main as it is.
class AddAccessAllowLists < ActiveRecord::Migration[8.1]
  KINDS = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate].freeze

  def up
    create_table :access_allow_lists do |t|
      t.string :name, limit: 40, null: false
      t.timestamps
      t.index :name, unique: true
    end

    create_table :access_allow_list_members do |t|
      t.references :access_allow_list, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :email, limit: 254, null: false
      t.timestamps
      t.index %i[access_allow_list_id email], unique: true, name: "index_access_list_members_on_list_and_email"
    end
    kinds(KINDS + %w[access_control access_list])
  end

  def down
    execute("DELETE FROM change_requests WHERE kind IN ('access_control', 'access_list')")
    kinds(KINDS)
    drop_table :access_allow_list_members
    drop_table :access_allow_lists
  end

  private

  def kinds(list)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{list.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
