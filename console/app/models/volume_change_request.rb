# Grow, Detach or Delete a volume from its instance's Disks tab, or an unattached one from the Disks screen (VOLUME-DISKS part 3,
# INSTANCE-DISKS-TAB, FR-7.1, ADR 0017; mockups instance-disks-dialogs.html, disks-dialogs.html#grow and #delete). Each is a change of the one file that declares the volume: its instance's file, written again with the
# console's last values, or for an unattached volume its volumes file.
#
# Grow takes a larger size only: more than both the size vSphere has and the size Terraform's state records, as the
# plan would otherwise shrink it, and never on state's word alone (VOLUMES-SPIKE quirk 1). Growing an attached volume
# powers its instance off for the apply and on again (owner, 2026-12-20): the plan shows it and approval confirms it,
# and it is refused on the console's own instance, which runs the worker doing it. An unattached volume grows with no
# downtime.
#
# Delete takes the volume's name typed and a new code (the controller checks both), and is refused while a
# service has a path on it (owner, 2026-12-19). Until VOLUME-ROLES records where a role keeps its data, a service has a
# path on a volume when an input in main's services file names /srv/<name> or a path under it. The file is written
# without the volume, so without its prevent_destroy, for that apply only. It is refused while the volume is attached:
# Terraform would delete the file before it takes it off the instance (VOLUME-DELETE-ATTACHED).
#
# Detach (VOLUME-DELETE-ATTACHED) takes an attached volume off its running instance and keeps its file, in the instance's own
# volumes file. No name and no code: nothing is lost. Refused while a service has a path on it, while the instance is off (it
# can't be unmounted there), and on the console's own instance.
class VolumeChangeRequest
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PastCapacity

  ACTIONS = %w[grow detach delete].freeze

  attribute :action, :string
  attribute :volume_id, :integer
  attribute :size_gb, :integer
  attribute :accept_warning, :boolean, default: false

  validates :action, inclusion: { in: ACTIONS }
  validate :volume_allowed
  validate :disk_removable, if: :detach?
  validate :size_allowed, if: -> { errors.none? && grow? }
  validate -> { warn_or_refuse(disk_result(size_gb, releasing: volume.reserved_gb)) }, if: -> { errors.none? && grow? }

  def grow? = action == "grow"

  def detach? = action == "detach"

  # Whether the last ESXi host test found that the console may not take disks off instances. When it couldn't tell, or hasn't
  # asked yet, the host's answer to the request is the last word (Runs::DetachWork).
  def forbidden? = detach? && Integrations::RemoveDisk.held == "no"

  def volume = (@volume ||= volume_id ? Volume.current.find_by(id: volume_id) : nil)

  # The instance it is attached to, or nil for an unattached one.
  def instance = (@instance ||= volume&.instance_name && Instance.current.find_by(tenant: volume.tenant, name: volume.instance_name))

  # The size it can't go below or stay at: what vSphere has, and what Terraform's state records, whichever is more, and
  # the size shown. An attached volume's size in vSphere may not be known here: the worker reads it from the VM before
  # it proposes and again before it applies, and refuses a grow to no more than that (Runs::VolumeSize).
  def floor_gb = [ volume&.real_gb, volume&.recorded_gb, (volume&.size_gb if volume&.real_gb.nil?) ].compact.max

  # Why the volume alone can't be grown, in the few words its card shows in place of Grow (INSTANCE-DISKS-TAB), or nil.
  # What holds its whole instance is said once, above the cards.
  def short_refusal
    return unless refusal

    return "Runs the console" if instance && MoveRequest.console_vm?(instance)
    return "Refresh first" unless instance && in_file?
    return "Finish the detach first" if ChangeRequest.detaching_on(instance.tenant, instance.name)
    return "Refresh first" unless detach?
    return "Finish the open change first" if services_change || pending_file_refusal(instance.name)
    return "Start #{instance.name} first" unless instance.running?

    return "Finish the move of its data first" if DataMoveHold.unfinished(instance.tenant, instance.name)

    use_refusal ? "In use: can't detach" : "Refresh first"
  end

  # Services whose inputs on main name a path on the volume: [role, input] pairs (Volume.users). services: the instance's
  # recorded services, when the caller read them already (the Disks screen, for every row at once).
  def users(services = nil)
    return [] unless instance

    Volume.users(services || InstanceService.for(instance)&.services, volume.mount)
  end

  # Why it can't be changed here at all, or nil. Shown in place of the form and on the row.
  def refusal
    return "That volume is gone." unless volume
    return tenant_refusal if tenant_refusal
    return "Its instance, #{volume.instance_name}, isn't current: refresh, then #{action} it." if volume.instance_name && instance.nil?
    return instance_refusal if instance
    return "It isn't attached to an instance." if detach?
    return "Its volumes file isn't on main yet: refresh, then #{action} it." if volume.volumes_file.blank?
    if (open = ChangeRequest.pending_volumes_file(volume.tenant, volume.volumes_file))
      return "Change ##{open.id} changes its volumes file: finish it first."
    end

    ChangeRequest.hold_refusal([ volume.tenant ])
  end

  # The name of a volume that a Delete here has deleted, or nil: asked again from a page opened before, it is done.
  def self.deleted_name(id)
    volume = Volume.find_by(id:) or return
    deletes = ChangeRequest.where(kind: "volume_delete", state: "applied", root: volume.tenant, volume_path: volume.path)
    volume.name if deletes.joins(:apply_run).exists?([ "COALESCE(runs.finished_at, runs.started_at) >= ?", volume.observed_at ])
  end

  def conflict_message = "Another change of #{volume&.name || 'this volume'}'s file was opened just now: open it from Activity, or try again."

  def submit!(actor:)
    return nil unless valid?

    RequestLock.in_words(self) do
      RequestLock.hold(self) { ChangeRequest.propose!(root: volume.tenant, title:, files:, actor:, kind: "volume_#{action}", volume_path: volume.path) }
    end
  end

  private

  # Of a tenant being deleted, a volume can only be deleted, and not once the change that takes its root is open.
  def tenant_refusal
    tenant = Tenant.current.networked.find_by(key: volume.tenant, state: "deleting") or return
    return "Tenant #{tenant.name} is being deleted: its volumes can only be deleted." unless action == "delete"

    last = tenant.delete_change_request
    "Change ##{last.id} deletes tenant #{tenant.name}: finish it first." if last&.tenant_step == "remove" && last.pending?
  end

  def instance_refusal
    refusal = ResizeRequest.new(instance:).refusal(verb: "#{action} a volume")
    return refusal if refusal
    return "#{instance.name}'s file on main doesn't declare #{volume.name}: refresh, then #{action} it." unless in_file?
    if (open = ChangeRequest.detaching_on(instance.tenant, instance.name)) # one that stopped, its volume perhaps unmounted
      return "#{open.detach_first}."
    end
    # A services change open for the instance may put a path on the volume once it is applied.
    if !grow? && (open = services_change)
      return "Change ##{open.id} changes #{instance.name}'s services: finish it first."
    end
    # The console's own instance: powering it off would stop the worker in the middle of the Grow.
    return "#{instance.name} runs the console: growing its volume would power it off mid-apply." if grow? && MoveRequest.console_vm?(instance)

    return nil if grow?

    detach? ? detach_refusal : delete_refusal
  end

  def in_file? = declared.any? { _1["path"] == volume.path }

  def services_change = ChangeRequest.pending.find_by(target_path: Generated::ServicesFile.path_for(instance.tenant, instance.name))

  def use_refusal
    done = detach? ? "detached" : "deleted"
    Volume.move_refusal(instance.tenant, instance.name, done:) || Volume.use_refusal(Volume.instance_services(instance.tenant, instance.name), volume.mount, done:) || Volume.kept_refusal(instance.tenant, instance.name, volume.name, done:)
  end

  def detach_refusal
    return "#{instance.name} runs the console: a volume can't be detached from it." if MoveRequest.console_vm?(instance)
    return "Start #{instance.name} first: a volume is unmounted there before it's detached." unless instance.running?

    use_refusal || pending_file_refusal(instance.name)
  end

  # Its own volumes file, which gains the volume, may be another change's: an Attach of one detached from it before.
  def pending_file_refusal(file) = ChangeRequest.pending_volumes_file(instance.tenant, file)&.then { "Change ##{_1.id} changes its volumes file: finish it first." }

  def disk_removable
    errors.add(:base, "The console isn't allowed to take disks off instances yet.") if errors.none? && forbidden?
  end

  # A service with a path on it, else that it is attached at all.
  def delete_refusal
    use_refusal || "#{Volume.attached_words(volume.name, instance.name)}."
  end

  def generated_values = (@generated_values ||= ChangeRequest.generated_values(instance))

  def declared = Array(generated_values&.fetch("volumes", nil))

  def title
    return "Detach volume #{volume.name} from #{instance.name} in #{volume.tenant_label}" if detach?

    where = instance ? "on #{instance.name}" : "(unattached, from #{volume.volumes_file})"
    grow? ? "Grow volume #{volume.name} #{where} to #{size_gb} GB in #{volume.tenant_label}" : "Delete volume #{volume.name} #{where} in #{volume.tenant_label}"
  end

  def files
    if instance
      return detach_files if detach?

      volumes = declared.filter_map { _1["path"] == volume.path ? (_1.merge("size_gb" => size_gb) if grow?) : _1 }
      return [ { "write" => generated_values.merge("volumes" => volumes) } ]
    end

    held = Volume.unattached.where(tenant: volume.tenant, volumes_file: volume.volumes_file).order(:path).map(&:file_values)
    volumes = held.filter_map { _1["path"] == volume.path ? (_1.merge("size_gb" => size_gb) if grow?) : _1 }
    [ { "volumes" => { "name" => volume.volumes_file, "volumes" => volumes } } ]
  end

  # The worker writes the volumes file again from main's (Runs::ProposeJob#rebuild_volumes_file!).
  def detach_files
    held = Volume.unattached.where(tenant: volume.tenant, volumes_file: instance.name).order(:path).map(&:file_values)
    [ { "write" => generated_values.merge("volumes" => declared.reject { _1["path"] == volume.path }) },
      { "volumes" => { "name" => instance.name, "volumes" => held + [ Generated::InstanceFile.volume_values(declared.find { _1["path"] == volume.path }) ] } } ]
  end

  def volume_allowed
    errors.add(:base, refusal) if refusal
  end

  def size_allowed
    return errors.add(:size_gb, "Its real size isn't known yet: refresh, then grow it") unless volume.real_gb || instance
    return errors.add(:size_gb, "Use a whole number of GB") unless size_gb
    return errors.add(:size_gb, "More than #{floor_gb} GB: a disk can grow, never shrink") unless size_gb > floor_gb

    errors.add(:size_gb, "Use a whole number of GB up to 65,536") if size_gb > 65_536
  end

  def reset_checks
    %i[@volume @instance @generated_values].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end
end
