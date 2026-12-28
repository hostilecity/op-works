# An instance moves between its tenant's rails (RAILS-MOVE, ADR 0026 section 9): what the change closes, opens and keeps with how far it
# is, and until when the rail that it left takes nothing new.
class MoveBetweenRails < ActiveRecord::Migration[8.1]
  KINDS = %w[request resize retire agent_version services access tenant move tidy revert tenant_root access_migrate access_control access_list volume_add volume_attach volume_grow volume_delete rebuild rename volume_detach put_back].freeze
  STEPS = %w[target_applied forgotten network_applied restarted addressed dns done].freeze

  def change
    add_column :change_requests, :rail_move, :jsonb
    add_column :tenant_rails, :held_until, :datetime
    reversible do |way|
      way.up { known(KINDS + [ "rail_move" ], STEPS + %w[closed carded]) }
      way.down { known(KINDS, STEPS) }
    end
  end

  private

  def known(kinds, steps)
    remove_check_constraint :change_requests, name: "change_requests_kind"
    remove_check_constraint :change_requests, name: "change_requests_move_step_known"
    add_check_constraint :change_requests, "kind IN (#{kinds.map { "'#{_1}'" }.join(', ')})", name: "change_requests_kind"
    add_check_constraint :change_requests, "move_step IS NULL OR move_step IN (#{steps.map { "'#{_1}'" }.join(', ')})", name: "change_requests_move_step_known"
  end
end
