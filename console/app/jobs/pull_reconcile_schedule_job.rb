# Every hour (config/recurring.yml): the console's open pull requests swept, and each whose change can't go on closed
# (CHANGE-PR-CLEANUP, Runs::PullReconcileJob). Skipped while GitHub isn't set up.
class PullReconcileScheduleJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integrations::GithubApp.integration.set_up?

    Runs.reconcile_pulls!(actor: Audit::SYSTEM)
  end
end
