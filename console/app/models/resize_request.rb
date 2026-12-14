# Resize an instance (P2-RESIZE-RETIRE, FR-2.3, AC-2.2; mockup instance.html card E): a new size from the catalog or
# custom, checked against the host's capacity net of the size it has now, and proposed as a change that writes its
# generated file again with the console's last values and the new size. The disk can grow, never shrink, for every VM,
# created, imported or moved (VM-ONE-SHAPE): the plan's disk check refuses anything but a grow; a protected instance
# doesn't shrink at all. Only a file the console generated can be resized: a hand-written one is converted in a
# pull request first. vCPU or memory changes need the VM off, which approval confirms (ChangeRequest#approve!).
class ResizeRequest
  include ActiveModel::Model
  include ActiveModel::Attributes
  include SizeFields

  attribute :size, :string # an InstanceType id, or "custom"
  attribute :vcpus, :integer
  attribute :memory_gb, :integer
  attribute :disk_gb, :integer
  attribute :accept_warning, :boolean, default: false

  attr_reader :instance

  validate :resizable
  validate :size_is_known, if: -> { errors.none? }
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

  # Why it can't be resized here at all, or nil. Shown in place of the form.
  def refusal
    return "#{instance.name} isn't created yet: resize it once main is applied." unless instance.in_state && instance.in_git
    return "Its size isn't known yet: refresh, then resize." unless current.values.all?
    return "Its file is hand-written: convert it to the generated form in a pull request whose plan shows no changes, then resize here." unless generated_values
    # Values from before VM-ONE-SHAPE: its file can't be written until they're backfilled or a plan reads the converted one.
    return "Its disk label isn't known yet: refresh, then resize." unless generated_values.key?("disk_label")
    return "#{instance.name} already has a change waiting (##{pending_change.id}): finish it first." if pending_change
    if (tidy = ChangeRequest.pending_tidy_for(instance.name)) # TENANT-MOVE
      return "#{instance.name}'s move's tidy change (##{tidy.id}) is still open: apply it first."
    end
    if (move = ChangeRequest.untidy_move_of(instance.name))
      return "#{instance.name}'s move (##{move.id}) still has its import and removed files on main: open its tidy change from the move's page and apply it first."
    end
    return ChangeRequest.hold_refusal([ instance.tenant ]) if ChangeRequest.hold_refusal([ instance.tenant ])

    nil
  end

  def power_off? = resources_known? && (resources[:vcpus] != current[:vcpus] || resources[:memory_gb] != current[:memory_gb])

  # A bigger disk grows inside the guest by itself only when the VM was created with cloud-init's grow-root timer, as
  # its request's apply recorded on the instance (review R91-4, VM-ONE-SHAPE). An imported VM's doesn't: the form points
  # to the README's disk-resize runbook.
  def grows_in_guest? = instance.guest_grows_disk

  def capacity = (@capacity ||= Capacity.new)

  def capacity_result
    @capacity_result ||= resources_known? && current.values.all? ? capacity.check(**resources, releasing: current) : nil
  end

  # Creates the change and starts its propose run. Returns the change, or nil when the form has errors.
  def submit!(actor:)
    return nil unless valid?

    under_request_lock do
      values = generated_values.merge("num_cpus" => resources[:vcpus], "memory_mb" => resources[:memory_gb] * 1024, "disk_gb" => resources[:disk_gb])
      size = "#{resources[:vcpus]} vCPU, #{resources[:memory_gb]} GB, #{resources[:disk_gb]} GB"
      ChangeRequest.propose!(root: instance.tenant, title: "Resize #{instance.name} in #{instance.tenant_label} to #{size}", files: [ { "write" => values } ],
                             actor:, kind: "resize")
    end
  end

  private

  # A disk left empty keeps the size it has: a catalog size's smaller default would otherwise read as a shrink.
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

  def resizable
    reason = refusal and errors.add(:base, reason)
  end

  def size_allowed
    wanted = resources
    if wanted[:disk_gb] < current[:disk_gb]
      errors.add(:disk_gb, "can't shrink: #{wanted[:disk_gb]} GB is less than the #{current[:disk_gb]} GB it has")
    end
    if instance.protected
      %i[vcpus memory_gb].each do |field|
        errors.add(field, "can't shrink: #{instance.name} is protected") if wanted[field] < current[field]
      end
    end
    errors.add(:base, "That is the size it has: choose a different size or a bigger disk.") if errors.none? && wanted == current
  end

  def fits_capacity = warn_or_refuse(capacity_result)
end
