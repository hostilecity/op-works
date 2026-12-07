# Every day (config/recurring.yml): a size check of each current instance (P5-SIZES, FR-5.5), so growth shows on its
# Backups card. Skipped while VM access isn't set up.
class SizeChecksJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up?

    Instance.current.where(in_git: true, in_state: true).pluck(:project, :name).each do |project, name|
      Runs.check_sizes!(project:, name:, actor: Audit::SYSTEM)
    end
  end
end
