module Runs
  # Records what a project's plan saw on its instances (P1-IMPORT). An instance no longer in git or state is marked
  # removed, not deleted, so its history stays. Protection and the OS are kept: the plan says nothing of either, except
  # that a VM imported from before the console gets the OS the owner gave (OQ-5, config/console.yml imported_os).
  class InstanceSync
    def initialize(run:, project:, plan:, now:)
      @run = run
      @project = project
      @plan = plan
      @now = now
    end

    def call
      seen = @plan.instances
      Instance.transaction do
        seen.each { record(_1) }
        Instance.where(project: @project, removed_at: nil).where.not(name: seen.map(&:name)).update_all(removed_at: @now, updated_at: @now)
      end
      seen.size
    end

    private

    def record(found)
      instance = Instance.find_or_initialize_by(project: @project, name: found.name)
      instance.assign_attributes(**found.to_h.except(:name), observed_at: @now, last_plan_run: @run, removed_at: nil)
      instance.os ||= Rails.configuration.x.console.fetch(:imported_os) if found.in_state && instance.new_record?
      instance.protected = true if instance.new_record? && @project == "platform" && found.name == "console" # its own VM (FR-1.2)
      instance.save!
    end
  end
end
