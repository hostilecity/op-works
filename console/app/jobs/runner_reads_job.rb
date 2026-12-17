# Every 5 minutes (config/recurring.yml): a read of each current VM whose services on main include the GitHub runner
# (SERVICE-TABS-RUNNER, FR-4.2), so its tab's status, current job and last jobs are at most a few minutes old. A VM
# already being read is skipped (Runs.read_runner!). Skipped while VM access or GitHub isn't set up. These reads stay
# out of Activity unless they fail (Run.listed), and successful ones are pruned after a week (owner, 2026-12-17).
class RunnerReadsJob < ApplicationJob
  queue_as :default

  def perform
    Run.prune_scheduled_reads!("runner_read")
    return unless Integration.for("vm_access").set_up? && Integration.for("github").set_up?

    current = Instance.current.pluck(:tenant, :name).to_set
    InstanceService.where(state: "generated").where("jsonb_exists(services, ?)", "github_runner").pluck(:tenant, :name).each do |tenant, name|
      Runs.read_runner!(tenant:, name:, actor: Audit::SYSTEM) if current.include?([ tenant, name ])
    end
  end
end
