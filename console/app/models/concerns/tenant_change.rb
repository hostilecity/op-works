# A change of a tenant or of one of its rails is for what that was when it was asked for (review of RAILS-ADD-DROP): planned again
# after it moved on, it would make a network that nobody tracks, or take the rules from a rail that stays.
module TenantChange
  extend ActiveSupport::Concern

  # Whether its tenant, or its rail, points to another change by now, or to none. Not once it is merged: main has it then.
  def passed_on?
    return false unless kind == "tenant" && !merged?

    tenant = Tenant.by_key(tenant_key) or return true
    rail = tenant.all_rails.find { _1.key == tenant_rail } if tenant_rail
    return true if tenant_rail && rail.nil?

    case tenant_step
    when "create" then (rail || tenant).change_request_id != id
    when "root" then tenant.root_change_request_id != id
    when "assign" then tenant.all_rails.select { _1.assign_change_request_id == id }.then { |own| own.empty? || own.any?(&:dropping?) }
    else rail ? rail.drop_change_request_id != id || !rail.dropping? : tenant.delete_change_request_id != id || !tenant.state.eql?("deleting")
    end
  end

  # Whether GitHub may have merged it without the console knowing: only Try again finds out.
  def merge_unknown? = failed? && !merged? && approved_at.present? && plan_again?

  # Failed, and still to be tried again, when what it was for goes on without it: it is over, and its pull request is closed.
  def ended!(why, actor:)
    return unless failed? && plan_again?

    said = failure.to_s.strip
    said += "." unless said.empty? || said.end_with?(".")
    update!(state: "superseded", replan_head_sha: nil, joined_from: nil, failure: "#{said} #{why}".strip.first(1000))
    Audit.record(actor:, action: Audit::Actions::CHANGE_SUPERSEDED, target: self, changes: { "state" => %w[failed superseded] })
    close_pull!(actor:)
  end
end
