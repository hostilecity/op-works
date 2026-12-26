# Every day (config/recurring.yml): a size check of each current instance (P5-SIZES, FR-5.5), so its use and fill date
# show on Disks, and samples older than the window are removed. Checks are skipped while VM access isn't set up.
class SizeChecksJob < ApplicationJob
  queue_as :default

  def perform
    SizeSample.prune!
    return unless Integration.for("vm_access").set_up?

    (Instance.current.where(in_git: true, in_state: true).pluck(:tenant, :name) & Instance.checkable.to_a).each do |tenant, name|
      Runs.check_sizes!(tenant:, name:, actor: Audit::SYSTEM)
    end
  end
end
