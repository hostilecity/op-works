# Every day (config/recurring.yml): requests left unfinished for a week go, and the finished ones, whose changes stay
# (REQUEST-STEPS, InstanceDraft).
class InstanceDraftsJob < ApplicationJob
  queue_as :default

  def perform = InstanceDraft.stale.delete_all
end
