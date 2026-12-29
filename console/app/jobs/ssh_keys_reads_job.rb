# Every day (config/recurring.yml): which keys open each tenant's instances (SSH-KEYS), for Settings, SSH keys. The system's stay out
# of Activity unless they fail (Run.listed).
class SshKeysReadsJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up?

    tenants = Instance.checkable.map(&:first).uniq & Instance.where(in_git: true, in_state: true).distinct.pluck(:tenant)
    tenants.sort.each { Runs.read_ssh_keys!(tenant: _1, actor: Audit::SYSTEM) }
  end
end
