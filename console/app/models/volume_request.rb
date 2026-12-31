# Add a volume, or attach an unattached one, from an instance's Disks tab, or attach it from the Disks screen (VOLUME-DISKS,
# INSTANCE-DISKS-TAB, FR-7.1, ADR 0017; mockups instance-disks-dialogs.html, disks-dialogs.html#attach). Each is a change that writes the instance's generated file again with the
# console's last values and one more volume, at the next free SCSI unit, fixed from then on. An Add makes a new disk
# file, volumes/<instance>/<name>.vmdk; an Attach takes an unattached volume, in the same tenant's root only (owner,
# 2026-12-20), out of its volumes file. A name already used on the instance is refused. The instance's first volume
# turns disk.EnableUUID on, which powers it off and on again: the plan shows it and approval confirms it.
class VolumeRequest
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PastCapacity

  ACTIONS = %w[add attach].freeze

  attribute :action, :string
  attribute :instance_id, :integer
  attribute :name, :string
  attribute :size_gb, :integer
  attribute :volume_id, :integer
  attribute :accept_warning, :boolean, default: false

  validates :action, inclusion: { in: ACTIONS }
  validate :instance_allowed
  validate :volume_allowed, if: -> { errors.none? && attach? }
  validate :name_allowed, if: -> { errors.none? }
  validate :size_allowed, if: -> { errors.none? && !attach? }
  validate -> { warn_or_refuse(disk_result(size_gb)) }, if: -> { errors.none? && !attach? } # an attached one counts already

  def attach? = action == "attach"

  # The unattached volume an Attach takes.
  def volume = (@volume ||= attach? && volume_id ? Volume.unattached.find_by(id: volume_id) : nil)

  def instance = (@instance ||= instance_id ? Instance.current.find_by(id: instance_id) : nil)

  # The instances it may go on: every current one for an Add, those in the volume's tenant for an Attach.
  def instances = Instance.current.where(in_git: true, **(attach? && volume ? { tenant: volume.tenant } : {})).order(:name, :tenant)

  def volume_name = attach? ? volume&.name : name.to_s.strip

  def mount = "/srv/#{volume_name}"

  # Whether the change turns disk.EnableUUID on, which powers the instance off for the apply.
  def powers_off? = instance.present? && generated_values.present? && generated_values["disk_uuid"] != true

  # Why the instance can take no volume at all, or nil, once nothing else holds it (ResizeRequest#blocked): the Disks tab
  # shows its short reason in place of Add volume and Attach volume.
  def blocked
    name = instance.name
    if (detach = ChangeRequest.detaching_on(instance.tenant, name)) # one that stopped, its volume perhaps unmounted
      return Blocked.new(message: detach.detach_first, short: "[Finish the detach under way] first", target: detach)
    end
    return Blocked.new(message: "#{name} has no free SCSI unit for another volume", short: "No room for another volume") unless next_unit
    if instance.disk_count.nil?
      return Blocked.new(message: "#{name}'s disks haven't been read yet: refresh, then #{attach? ? 'attach' : 'add'} a volume", short: "Refresh first: its disks aren't read yet")
    end
    if instance.disk_count > 1 + current_volumes.size
      return Blocked.new(message: "#{name} has disks its file doesn't declare: add volumes once its file declares them", short: "Has disks the console doesn't manage")
    end
    # The console's own instance: its first volume powers it off, stopping the console in the middle of the apply.
    return unless MoveRequest.console_vm?(instance) && powers_off?

    Blocked.new(message: "#{name} runs the console: its first volume would power it off mid-apply", short: "Runs the console")
  end

  def generated_values
    return @generated_values if defined?(@generated_values)

    @generated_values = instance && ChangeRequest.generated_values(instance)
  end

  def conflict_message = "Another change for #{instance&.name || 'this instance'} was opened just now: open it from Activity, or try again."

  # Creates the change and starts its propose run. Returns the change, or nil when the form has errors.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.in_words(self) do
      RequestLock.hold(self) { ChangeRequest.propose!(root: instance.tenant, title:, files:, actor:, kind: "volume_#{action}") }
    end
  end

  private

  def title
    return "Attach #{volume.name} to #{instance.name} in #{instance.tenant_label}" if attach?

    "Add volume #{volume_name} (#{size_gb} GB) to #{instance.name} in #{instance.tenant_label}"
  end

  def current_volumes = Array(generated_values["volumes"])

  def files
    path = "volumes/#{instance.name}/#{volume_name}.vmdk"
    added = (attach? ? volume.file_values : { "name" => volume_name, "size_gb" => size_gb, "path" => path, "create_directories" => false }).merge("unit" => next_unit)
    write = { "write" => generated_values.merge("disk_uuid" => true, "volumes" => current_volumes + [ added ]) }
    return [ write ] unless attach?

    left = Volume.unattached.where(tenant: volume.tenant, volumes_file: volume.volumes_file).where.not(id: volume.id).order(:path).map(&:file_values)
    [ write, { "volumes" => { "name" => volume.volumes_file, "volumes" => left } } ]
  end

  # The first SCSI unit no volume of the instance has (ADR 0017's amendment: 1 to 6, then 8 to 15). On an instance created
  # from an image, the first after its last volume's: Terraform matches that one's disks by their place, so a volume put in the
  # gap a Detach left would be taken for the one behind it (Runs::TerraformPlan#added_ahead).
  def next_unit
    used = current_volumes.map { _1["unit"] }
    free = Generated::InstanceFile::VOLUME_UNITS - used
    generated_values["image_ovf"].present? ? free.find { _1 > used.max.to_i } : free.first
  end

  def instance_allowed
    return errors.add(:instance_id, "Choose an instance") unless instance
    return errors.add(:instance_id, "#{instance.name} is in another tenant: a volume is attached only within its own") if attach? && volume && volume.tenant != instance.tenant

    refusal = ResizeRequest.new(instance:).refusal(verb: attach? ? "attach a volume" : "add a volume") || blocked&.message
    errors.add(:instance_id, refusal) if refusal
  end

  def volume_allowed
    return errors.add(:volume_id, "Choose a volume") unless volume_id
    return errors.add(:volume_id, "That volume isn't unattached any more") unless volume
    return errors.add(:volume_id, "Its volumes file isn't on main yet: refresh, then attach it") if volume.volumes_file.blank?
    return errors.add(:volume_id, "Its size isn't known yet: refresh, then attach it") unless volume.declared_gb

    open = ChangeRequest.pending_volumes_file(volume.tenant, volume.volumes_file)
    errors.add(:volume_id, "Change ##{open.id} changes its volumes file: finish it first") if open
  end

  def name_allowed
    return errors.add(:name, "Use 1 to 12 lowercase letters, digits and hyphens, starting with a letter") unless Generated::InstanceFile::VOLUME_NAME.match?(volume_name)
    return errors.add(:name, "#{instance.name} already has a volume named #{volume_name}") if current_volumes.any? { _1["name"] == volume_name }
    return if attach?

    # The datastore is every tenant's: a file of that path in any root is taken.
    path = "volumes/#{instance.name}/#{volume_name}.vmdk"
    errors.add(:name, "#{path} is already a volume: choose another name") if Volume.current.exists?(path:)
  end

  def size_allowed
    errors.add(:size_gb, "Use a whole number of GB from 1 to 65,536") unless size_gb&.between?(1, 65_536)
  end

  def reset_checks
    %i[@volume @instance @generated_values].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end
end
