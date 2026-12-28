# Every day (config/recurring.yml): the deploy keys that approved instances still wait for (SSH-KEYS), as they were off or couldn't
# be reached. One that is started from the console gets them then.
class OwedSshKeysJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up?

    SshKey.deploy.where.not(everywhere_at: nil).order(:tenant).each { |key| Runs.put_owed_keys!(key) }
  end
end
