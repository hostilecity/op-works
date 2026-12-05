# Every Sunday at 03:00 UTC (config/recurring.yml): the weekly image build (P3-BUILD, FR-3.1), started by the system,
# unless one is already queued or running.
class ScheduledImageBuildJob < ApplicationJob
  queue_as :default

  def perform = Image.build!(actor: Audit::SYSTEM)
end
