module Runs
  # Records what a tenant root's plan saw on its instances (P1-IMPORT). An instance no longer in git or state is marked
  # removed, not deleted, so its history stays. Protection and the OS are kept: the plan says nothing of either, except
  # that the six VMs imported from before the console get the OS the owner gave (OQ-5, config/console.yml).
  #
  # With main's checkout (repo), it also records the values of an instance file in the console's generated form
  # (file_values): one the console wrote, or one converted to that form by hand, byte for byte what the console would
  # write from the values its module call declares. ChangeRequest.generated_values falls back to them.
  class InstanceSync
    # tenant: the key of the tenant whose root was planned.
    def initialize(run:, tenant:, plan:, now:, repo: nil)
      @run = run
      @tenant = tenant
      @plan = plan
      @now = now
      @repo = repo
    end

    # A VM a move holds (TENANT-MOVE) is neither recorded in the target nor marked removed from the source until the
    # move's step 5 moves its row.
    # Nor is one that a rename renamed since this plan's run started, or that was merged by hand (ChangeRequest.renames_unsettled).
    def call
      seen = @plan.instances
      moving = ChangeRequest.moving_names(@tenant) | ChangeRequest.renames_unsettled(@tenant, seen: seen.map(&:name), since: @run.started_at)
      @image_families = Image.where(ova_path: seen.filter_map(&:ovf_path)).pluck(:ova_path, :family).to_h
      Instance.transaction do
        seen.reject { moving.include?(_1.name) }.each { record(_1) }
        # A removed VM's Fleet Security host goes with it (FLEET-AGENT-SERVICE): its retire copied the id already, and a VM
        # requested again under the name, which reuses this row, must never take that host for its own.
        Instance.where(tenant: @tenant, removed_at: nil).where.not(name: seen.map(&:name) + moving)
                .update_all(removed_at: @now, updated_at: @now, **FLEET_HOST_CLEARED)
      end
      # Open Instances pages reload (review R76-10).
      Turbo::StreamsChannel.broadcast_refresh_later_to(:instances)
      seen.size
    end

    # Its deploy key goes with it too (InstanceKey).
    FLEET_HOST_CLEARED = { fleet_host_id: nil, fleet_liveness: nil, fleet_read_at: nil, deploy_key: nil, old_deploy_keys: [] }.freeze

    private

    def record(found)
      instance = Instance.find_or_initialize_by(tenant: @tenant, name: found.name)
      appears = instance.new_record? || instance.removed_at
      instance.assign_attributes(**found.to_h.except(:name, :declared), file_values: file_values(found), observed_at: @now, last_plan_run: @run, removed_at: nil)
      instance.assign_attributes(power_of(instance, found, appears))
      instance.assign_attributes(FLEET_HOST_CLEARED) if instance.removed_at_was # seen again: a new VM, whatever an old row kept
      instance.os ||= console.fetch(:imported_os) if instance.new_record? && imported?(found.name)
      family = family_of(instance)
      # What was said by hand holds until its image tells, or another VM takes the name, which may run another system.
      instance.assign_attributes(family: nil, family_by_hand: false) if instance.removed_at_was || (instance.family_by_hand && family)
      instance.family ||= family
      # A VM first seen here, or seen again under a retired one's name: whether it grows its disk by itself, from the
      # request that created it, when the console did, and with which of the console's keys (ApplyJob records them too, on a
      # row that exists by then).
      if appears
        request = ChangeRequest.creating_request(instance)
        instance.assign_attributes(guest_grows_disk: request&.guest_grows_disk || false, console_key: request&.console_key, ssh_keys: request&.ssh_keys, deploy_key: request&.instance_key&.then { InstanceKey.record(_1) }, system_disk: nil)
      end
      instance.protected = true if instance.new_record? && console_vm?(found.name) # its own VM (FR-1.2), as console.yml's console_vm names it
      instance.save!
      PostgresUse.made!(instance, request) if appears && request&.applied?
    end

    # Its power, unless a stop, a start or a look at one saw it after this plan began (INSTANCE-POWER). Seen running by a later
    # plan, whoever started it, it isn't stopped from the console any more; nor is a new one under an old one's name.
    # While a stop is on its way it is still running for a while, and so is one that a change turned on until it is stopped again.
    def power_of(instance, found, appears)
      return Instance::NOT_STOPPED.merge(power_seen_at: nil, stop_owed_for: nil) if appears
      return { power_state: instance.power_state_was } if instance.power_seen_at&.after?(@run.started_at)
      return {} if instance.stopped_at.nil? || instance.stop_owed_for || found.power_state == "off" || @run.started_at < instance.stopped_at || Reboot.on([ @tenant ]).exists?([ "parameters->>'instance' = ?", found.name ])

      Instance::NOT_STOPPED
    end

    # Its image family (ADR 0020): the console build its OVA came from; console.yml's default_image, which requests used
    # before the first promotion, is Debian 13's; for the six imported VMs, the family whose label is imported_os (OQ-5).
    # Never guessed from a name or a guest ID: anything else stays unknown.
    def family_of(instance)
      return @image_families[instance.ovf_path] if @image_families.key?(instance.ovf_path)
      return ImageFamilies::DEFAULT_IMAGE if instance.ovf_path.present? && instance.ovf_path == console[:default_image].to_h.symbolize_keys[:ovf_path]

      ImageFamilies.all.values.find { _1.label == console[:imported_os] }&.key if imported?(instance.name)
    end

    def console = Rails.configuration.x.console

    # The declared values, when main's instance file is exactly the generated file rendered from them; else nil.
    def file_values(found)
      return nil unless @repo && found.declared

      path = @repo.join(Generated::Writer.path_for(@tenant, found.name))
      return nil unless path.file? && !path.symlink?

      text = path.read
      # A renamed one's file ends with its moved block, which its plan doesn't show (INSTANCE-RENAME).
      file = Generated::InstanceFile.new(tenant: @tenant, **found.declared.symbolize_keys, moved_from: Generated::Moved.from(text, found.name))
      [ file.body, *file.former_bodies ].any? { Generated::Header.wraps?(text, _1) } ? found.declared : nil
    rescue ArgumentError
      nil
    end

    def imported?(name) = Array(console.fetch(:imported_instances, {})[@tenant.to_sym]).include?(name)

    # The console's own VM (config/console.yml console_vm: its tenant's key and its name), not a name written here.
    def console_vm?(name) = console.fetch(:console_vm).to_h.symbolize_keys.values_at(:tenant, :name) == [ @tenant, name ]
  end
end
