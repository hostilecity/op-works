# Every day (config/recurring.yml): the deploy keys that approved instances still wait for (SSH-KEYS), and those that are to go, as they were off or couldn't
# be reached. One that is started from the console gets them then.
class OwedSshKeysJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up?

    SshKey.deploy.where.not(everywhere_at: nil).order(:tenant).each { |key| Runs.put_owed_keys!(key) }
    SshKey.finish_removals!
    SshKeyRemoval.owed_tenants.each { |tenant| Runs.take_keys_off!(tenant:, actor: Audit::SYSTEM) }
  end
end
