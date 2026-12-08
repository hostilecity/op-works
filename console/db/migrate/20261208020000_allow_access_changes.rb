# A change of an instance's access policies (ACCESS-POLICIES, ADR 0016): writes or deletes its access_<name>.tf in the
# network project through a pull request, planned and applied by Terraform with OPNsense's credential.
class AllowAccessChanges < ActiveRecord::Migration[8.1]
  BEFORE = %w[request resize retire agent_version services].freeze
  AFTER = [ *BEFORE, "access" ].freeze

  def up = replace(AFTER)

  def down
    execute("DELETE FROM change_requests WHERE kind = 'access'")
    replace(BEFORE)
  end

  private

  def replace(kinds)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{kinds.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
