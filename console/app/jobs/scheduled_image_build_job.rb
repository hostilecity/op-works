# Every Sunday at 03:00 UTC (config/recurring.yml): the weekly image build (P3-BUILD, FR-3.1) of each enabled family, in
# config/image_families.yml's order (ADR 0020), queued by the system unless that family's is already queued or running.
# They run one after another.
class ScheduledImageBuildJob < ApplicationJob
  queue_as :default

  def perform = ImageFamilies.enabled.map { Image.build!(family: _1.key, actor: Audit::SYSTEM) }
end
