# Every 5 minutes (config/recurring.yml): a read of each current instance whose services on main include Cloudflare Tunnel
# (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8), so its tab's connections and version are at most a few minutes old. An instance
# already being read is skipped (Runs.read_tunnel!). Skipped while instance access or GitHub isn't set up. These reads
# stay out of Activity unless they fail or are cancelled (Run.listed, FR-1.4).
class TunnelReadsJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up? && Integrations::GithubApp.integration.set_up?

    current = Instance.current.pluck(:tenant, :name).to_set
    InstanceService.where(state: "generated").where("jsonb_exists(services, ?)", ServiceCatalog::TUNNEL).pluck(:tenant, :name).each do |tenant, name|
      Runs.read_tunnel!(tenant:, name:, actor: Audit::SYSTEM) if current.include?([ tenant, name ])
    end
  end
end
