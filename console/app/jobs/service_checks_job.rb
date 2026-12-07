# Every day (config/recurring.yml): an Ansible check of each instance that has services on main (P4-INSTALL, FR-4.2), so
# drift made by hand shows within a day without anyone pressing Check now. Skipped while VM access isn't set up.
class ServiceChecksJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up?

    current = Instance.current.pluck(:project, :name).to_set
    InstanceService.where(state: "generated").where.not(services: {}).find_each do |row|
      next unless current.include?([ row.project, row.name ])

      Runs.check_services!(project: row.project, name: row.name, actor: Audit::SYSTEM)
    end
  end
end
