# Every hour (config/recurring.yml): a read-only plan for each project, so drift is found within the hour (P1-DRIFT,
# AC-1.2) without anyone pressing Refresh. A project already planning is skipped.
class RefreshPlansJob < ApplicationJob
  queue_as :default

  def perform
    ChangeRequest.forget_expired_tokens!
    Runs.refresh_plans!(projects: Rails.configuration.x.console.fetch(:projects), actor: Audit::SYSTEM)
  end
end
