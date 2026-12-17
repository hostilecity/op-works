# Every hour (config/recurring.yml): the PostgreSQL tab's read of each current instance with postgres on main
# (SERVICE-TABS-POSTGRES), so the tab is never more than an hour old without anyone pressing Refresh. Skipped while VM
# access isn't set up.
class PostgresReadsJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up?

    current = Instance.current.pluck(:tenant, :name).to_set
    InstanceService.where(state: "generated").where("services ? 'postgres'").find_each do |row|
      next unless current.include?([ row.tenant, row.name ])

      Runs.read_postgres!(tenant: row.tenant, name: row.name, actor: Audit::SYSTEM)
    end
  end
end
