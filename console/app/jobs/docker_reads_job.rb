# Every hour (config/recurring.yml): the Docker tab's read of each current instance with docker on main
# (SERVICE-TABS-DOCKER). Skipped while Instance access isn't set up. These reads stay out of Activity unless they fail or
# are cancelled (Run.listed, FR-1.4).
class DockerReadsJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up?

    current = Instance.current.pluck(:tenant, :name).to_set
    InstanceService.where(state: "generated").where("jsonb_exists(services, ?)", "docker").pluck(:tenant, :name).each do |tenant, name|
      Runs.read_docker!(tenant:, name:, actor: Audit::SYSTEM) if current.include?([ tenant, name ])
    end
  end
end
