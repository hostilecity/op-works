# Every hour (config/recurring.yml): a read-only plan of each tenant's root, so drift is found within the hour (P1-DRIFT,
# AC-1.2) without anyone pressing Refresh. A root already planning is skipped.
class RefreshPlansJob < ApplicationJob
  queue_as :default

  def perform
    ChangeRequest.forget_expired_tokens!
    Runs.refresh_plans!(roots: Tenants::Roots.vm, actor: Audit::SYSTEM)
  end
end
