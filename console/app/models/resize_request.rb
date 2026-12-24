# Resize an instance (P2-RESIZE-RETIRE, FR-2.3, AC-2.2; mockup instance.html card E): a new size from the catalog or
# custom, checked against the host's capacity net of the size it has now, and proposed as a change that writes its
# generated file again with the console's last values and the new size. Resize changes vCPU and memory only: the system
# disk grows from the Disks screen (FR-2.3, ADR 0017 amendment) through this same change with disk_only, which writes the
# file's other values as they are and takes a larger disk only. The disk can grow, never shrink, for every VM, created,
# imported or moved (VM-ONE-SHAPE): the plan's disk check refuses anything but a grow; a protected instance doesn't
# shrink at all. Only a file the console generated can be resized: a hand-written one is converted in a pull request
# first. vCPU or memory changes need the VM off, which approval confirms (ChangeRequest#approve!).
class ResizeRequest
  include ActiveModel::Model
  include ActiveModel::Attributes
  include SizeFields
  include BlocksSetting

  # How a system disk's Grow is titled, which tells it from a resize (InstanceSettings).
  GROW_TITLE = "Grow".freeze

  attribute :size, :string # an InstanceType id, or "custom"
  attribute :vcpus, :integer
  attribute :memory_gb, :integer
  attribute :disk_gb, :integer
  attribute :accept_warning, :boolean, default: false
  attribute :disk_only, :boolean, default: false

  attr_reader :instance

  validate :disk_not_here, unless: :disk_only
  validate :resizable
  validate :size_is_known, if: -> { errors.none? && !disk_only }
  validate :disk_can_grow, if: -> { errors.none? && disk_only }
  validate :disk_is_known, if: -> { errors.none? && disk_only }
  validate :size_allowed, if: -> { errors.none? }
  validate :fits_capacity, if: -> { errors.none? }

  def initialize(instance:, **attributes)
    @instance = instance
    super(**attributes)
  end

  # What it has now, as vSphere last reported it. Memory is converted exactly here, not with Instance#memory_gb's
  # display rounding: the form compares it with the catalog and the new size, and a shrink check on 1000 MB must not
  # see a rounded 1 GB.
  def current = { vcpus: instance.num_cpus, memory_gb: instance.memory_mb && (instance.memory_mb / 1024.0).then { _1 == _1.floor ? _1.to_i : _1 }, disk_gb: instance.disk_gb }

  def generated_values
    return @generated_values if defined?(@generated_values)

    @generated_values = ChangeRequest.generated_values(instance)
  end

  # Why it can't be resized (or its disk grown: verb) here at all, or nil. The Size card shows its short reason in place
  # of Resize (SETTINGS-TAB), and the Disks tab in place of every button; the forms, the message (refusal).
  def blocked(verb: disk_only ? "grow" : "resize")
    name = instance.name
    done = disk_only ? "changed" : "resized"
    return block_absent("#{name} isn't created yet: #{verb} it once main is applied.", done) unless instance.in_state && instance.in_git
    if verb == "resize" && MoveRequest.console_vm?(instance)
      return block("#{name} runs the console: a resize would power it off mid-apply.", "Runs this console: can't be resized", lasting: true)
    end
    return block("Its size isn't known yet: refresh, then #{verb}.", "Refresh first: its size isn't known yet") unless current.values.all?
    unless generated_values
      return block("Its file is hand-written: convert it to the generated form in a pull request whose plan shows no changes, then #{verb} here.", "Managed by hand: can't be #{done} here", lasting: true)
    end
    # Values from before VM-ONE-SHAPE: its file can't be written until they're backfilled or a plan reads the converted one.
    return block("Its disk label isn't known yet: refresh, then #{verb}.", "Refresh first: its disk isn't read yet") unless generated_values.key?("disk_label")
    return block_open("#{name} already has a change waiting (##{pending_change.id}): finish it first.", pending_change) if pending_change

    blocked_by_tidy || blocked_by_hold([ instance.tenant ]) || blocked_by_backup || blocked_by_data_move
  end

  # A disk grow keeps the vCPU and memory it has; a resize, the disk.
  def resources = disk_only ? current.merge(disk_gb:) : super.merge(disk_gb: current[:disk_gb])

  def power_off? = !disk_only && resources_known? && (resources[:vcpus] != current[:vcpus] || resources[:memory_gb] != current[:memory_gb])

  # Why its filesystem couldn't be grown to a bigger disk (SYSTEM-DISK-GROW), said in the Grow button's place before it is
  # asked for; nil when it can, or its disk wasn't read yet: then the apply looks before it merges anything.
  def disk_refusal = SystemDisk.new(instance).refusal

  def moves_swap? = disk_only && SystemDisk.new(instance).moves_swap?

  def capacity = (@capacity ||= Capacity.new)

  # A grow keeps the memory it has, which needn't be a whole GB (Capacity#check takes it as it is): only the disk typed
  # must be known.
  def capacity_result
    known = disk_only ? disk_gb.is_a?(Integer) : resources_known?
    @capacity_result ||= known && current.values.all? ? capacity.check(**resources, releasing: current) : nil
  end

  # Creates the change and starts its propose run. Returns the change, or nil when the form has errors.
  def submit!(actor:)
    return nil unless valid?

    under_request_lock do
      ChangeRequest.propose!(root: instance.tenant, title:, files: [ { "write" => file_values } ], actor:, kind: "resize")
                   .tap { _1.update_columns(moves_swap: true) if moves_swap? }
    end
  end

  private

  def file_values
    return generated_values.merge("disk_gb" => disk_gb) if disk_only

    generated_values.merge("num_cpus" => resources[:vcpus], "memory_mb" => resources[:memory_gb] * 1024)
  end

  def title
    return "#{GROW_TITLE} #{instance.name}'s system disk in #{instance.tenant_label} to #{disk_gb} GB" if disk_only

    "Resize #{instance.name} in #{instance.tenant_label} to #{resources[:vcpus]} vCPU, #{resources[:memory_gb]} GB"
  end

  def disk_can_grow
    disk_refusal&.then { errors.add(:base, "#{_1}.") }
  end

  def disk_is_known
    return errors.add(:disk_gb, "is required") if disk_gb.nil?

    check_range(:disk_gb, SizeFields::RANGES.fetch(:disk_gb))
  end

  # A resize keeps the disk it has (resources): a catalog size's smaller default would otherwise read as a shrink.
  def default_disk_gb(_type) = current[:disk_gb]

  def disk_required? = false

  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending_for(instance)
  end

  def reset_checks
    super
    remove_instance_variable(:@pending_change) if defined?(@pending_change)
    remove_instance_variable(:@generated_values) if defined?(@generated_values)
  end

  # Resize doesn't change the disk: a form that still sends one is refused, pointing to Disks (VOLUME-DISKS).
  def disk_not_here
    errors.add(:base, "Resize doesn't change the disk: grow the system disk on its Disks tab.") if @attributes["disk_gb"].came_from_user?
  end

  def resizable
    reason = refusal and errors.add(:base, reason)
  end

  def size_allowed
    wanted = resources
    return errors.add(:disk_gb, "must be more than #{current[:disk_gb]} GB: a disk can grow, never shrink") if disk_only && wanted[:disk_gb] <= current[:disk_gb]

    if instance.protected
      %i[vcpus memory_gb].each do |field|
        errors.add(field, "can't shrink: #{instance.name} is protected") if wanted[field] < current[field]
      end
    end
    errors.add(:base, "That is the size it has: choose a different size.") if errors.none? && wanted == current
  end

  # A grow whose capacity couldn't be checked is refused, never let through unchecked.
  def fits_capacity
    return errors.add(:base, "The host's capacity couldn't be checked: refresh, then grow.") if disk_only && capacity_result.nil?

    warn_or_refuse(capacity_result)
  end
end
