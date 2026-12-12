# Moving a VM into its project's tenant (ACCESS-SEGMENTS, ADR 0021 section 4): a change of its instance file, or an
# override beside a hand-written one, applied in place, then the guest rebooted and its DNS record planned again.
class AllowMoveChanges < ActiveRecord::Migration[8.1]
  BEFORE = %w[request resize retire agent_version services access tenant].freeze
  AFTER = [ *BEFORE, "move" ].freeze

  def up = replace(AFTER)

  def down
    execute("DELETE FROM change_requests WHERE kind = 'move'")
    replace(BEFORE)
  end

  private

  def replace(kinds)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    add_check_constraint :change_requests, "kind IN (#{kinds.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
  end
end
