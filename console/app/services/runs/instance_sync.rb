module Runs
  # Records what a project's plan saw on its instances (P1-IMPORT). An instance no longer in git or state is marked
  # removed, not deleted, so its history stays. Protection and the OS are kept: the plan says nothing of either, except
  # that the six VMs imported from before the console get the OS the owner gave (OQ-5, config/console.yml).
  #
  # With main's checkout (repo), it also records the values of an instance file in the console's generated form
  # (file_values): one the console wrote, or one converted to that form by hand, byte for byte what the console would
  # write from the values its module call declares. ChangeRequest.generated_values falls back to them.
  class InstanceSync
    def initialize(run:, project:, plan:, now:, repo: nil)
      @run = run
      @project = project
      @plan = plan
      @now = now
      @repo = repo
    end

    def call
      seen = @plan.instances
      @image_families = Image.where(ova_path: seen.filter_map(&:ovf_path)).pluck(:ova_path, :family).to_h
      Instance.transaction do
        seen.each { record(_1) }
        Instance.where(project: @project, removed_at: nil).where.not(name: seen.map(&:name)).update_all(removed_at: @now, updated_at: @now)
      end
      # Open Instances pages reload (review R76-10).
      Turbo::StreamsChannel.broadcast_refresh_later_to(:instances)
      seen.size
    end

    private

    def record(found)
      instance = Instance.find_or_initialize_by(project: @project, name: found.name)
      instance.assign_attributes(**found.to_h.except(:name, :declared), file_values: file_values(found), observed_at: @now, last_plan_run: @run, removed_at: nil)
      instance.os ||= console.fetch(:imported_os) if instance.new_record? && imported?(found.name)
      instance.family ||= family_of(instance)
      instance.protected = true if instance.new_record? && @project == "platform" && found.name == "console" # its own VM (FR-1.2)
      instance.save!
    end

    # Its image family (ADR 0020): the console build its OVA came from; console.yml's default_image, which requests used
    # before the first promotion, is Debian 13's; for the six imported VMs, the family whose label is imported_os (OQ-5).
    # Never guessed from a name or a guest ID: anything else stays unknown.
    def family_of(instance)
      return @image_families[instance.ovf_path] if @image_families.key?(instance.ovf_path)
      return VmRequest::FAMILY if instance.ovf_path.present? && instance.ovf_path == console[:default_image].to_h.symbolize_keys[:ovf_path]

      ImageFamilies.all.values.find { _1.label == console[:imported_os] }&.key if imported?(instance.name)
    end

    def console = Rails.configuration.x.console

    # The declared values, when main's instance file is exactly the generated file rendered from them; else nil.
    def file_values(found)
      return nil unless @repo && found.declared

      path = @repo.join(Generated::Writer.path_for(@project, found.name))
      return nil unless path.file? && !path.symlink?

      body = Generated::InstanceFile.new(project: @project, **found.declared.symbolize_keys).body
      Generated::Header.wraps?(path.read, body) ? found.declared : nil
    rescue ArgumentError
      nil
    end

    def imported?(name) = Array(console.fetch(:imported_instances, {})[@project.to_sym]).include?(name)
  end
end
