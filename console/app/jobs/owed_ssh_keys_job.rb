# Every day (config/recurring.yml): the deploy keys that approved instances still wait for (SSH-KEYS), as they were off or couldn't
# be reached. One that is started from the console gets them then.
class OwedSshKeysJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("vm_access").set_up?

    Instance.current.where.not(deploy_key: nil).distinct.order(:tenant).pluck(:tenant).each { |tenant| Runs.put_owed_keys!(tenant) }
  end
end
