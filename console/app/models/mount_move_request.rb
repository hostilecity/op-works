# Move one of a service's data paths to another disk of its instance (MOUNT-MOVE, FR-7.3): PostgreSQL's data directory, to
# one of the instance's volumes or back to the system disk. A services change of its own, the only one that may change where
# a service's data is: it records the new placement in the services file, and its apply moves the data (Runs::DataMove).
# "Set at install" stands for every other change (ServicesRequest).
#
# A move that was merged and stopped before the data moved holds the instance's services as any merged change does. It is
# tried again (Plan again), or taken back by a move to where the data was, which takes its place: the data is there, so
# only the file and what the role sets change.
#
# Its backup is taken before the change opens (back_up!, Runs::BackupNowJob#open_move), when the instance has one.
class MountMoveRequest
  include ActiveModel::Model

  # The paths a move can take, by service.
  MOVABLE = { "postgres" => %w[data_volume] }.freeze
  # An instance without a backup may move: the old copy is kept. True would refuse it.
  NEEDS_BACKUP = false
  # The system disk where a volume's name is meant: longer than any volume's may be (Generated::InstanceFile::VOLUME_NAME).
  SYSTEM_DISK = "the-system-disk".freeze
  NOT_OPENED = "The backup succeeded, but the move wasn't opened".freeze

  attr_reader :instance, :service, :input, :to

  validate :movable
  validate :placement_fits, if: -> { errors.none? }

  # to: the volume's name, or nil for the system disk. backup_run: the backup it was opened after, or nil.
  def initialize(instance:, to:, service: "postgres", input: "data_volume", backup_run: nil)
    @instance = instance
    @to = to.presence
    @service = service
    @input = input
    @backup_run = backup_run
    super()
  end

  def from = placement.current.dig(service, input)

  def backup? = RebuildRequest.backup?(instance)

  # Why nothing can be moved here at all, or nil.
  def refusal
    return "Only PostgreSQL's data can be moved to another disk so far." unless MOVABLE.fetch(service, []).include?(input)
    return "#{instance.name} runs this console: its database can't be moved from here." if MoveRequest.console_vm?(instance)
    return placement.refusal if placement.refusal
    return "PostgreSQL isn't on #{instance.name}." unless placement.current.key?(service)
    return "Start #{instance.name} first: its data is copied there." unless instance.running?

    "#{instance.name} has no backup: set one up first." if NEEDS_BACKUP && !backup?
  end

  # The change, or nil with errors.
  def submit!(actor:)
    return nil unless valid?

    change = placement.submit!(actor:, title: "Move #{label} on #{instance.name} in #{instance.tenant_label} to #{self.class.disk(to)}")
    placement.errors.each { errors.add(:base, _1.message) } unless change
    change
  end

  # Starts the backup that opens the move once it succeeded. Returns the run, or nil with errors.
  def back_up!(actor:)
    return nil unless valid?
    return refused("#{instance.name} has no backup to take first.") unless backup?

    Runs.back_up_now!(tenant: instance.tenant, name: instance.name, actor:, move_to: to || SYSTEM_DISK) || refused("A backup of #{instance.name} is running already: move it once that ends.")
  rescue Runs::Rebooting => e
    refused(e.message)
  end

  def self.disk(volume) = volume ? "volume #{volume}" : "the system disk"

  def label = placement.catalog.fetch(service).placement_label(input)

  private

  def refused(why)
    errors.add(:base, why)
    nil
  end

  def placement = (@placement ||= Placement.new(instance:, service:, input:, to:, backup_run: @backup_run))

  def movable = refusal&.then { errors.add(:base, _1) }

  def placement_fits
    return errors.add(:base, "#{label} is on #{self.class.disk(to)} already.") if to == from

    placement.errors.each { errors.add(:base, _1.message) } unless placement.valid?
  end

  # The services change it opens: main's services with this one path placed elsewhere.
  class Placement < ServicesRequest
    def initialize(instance:, service:, input:, to:, backup_run: nil)
      super(instance:, services: {})
      @service_moved, @input, @to, @backup_run = service, input, to, backup_run
    end

    def services
      inputs = current.fetch(@service_moved, {}).except(@input)
      current.merge(@service_moved => @to ? inputs.merge(@input => @to) : inputs)
    end

    # Main's: a stopped move is on main before a plan has recorded it.
    def current = taken_back ? taken_back.files.first.dig("services", "services") : super

    # The stopped move this one takes back: it goes to where that one's data was.
    def taken_back
      open = open_change
      open if open&.move_to_take_back? && open.data_move.slice("service", "input", "from") == { "service" => @service_moved, "input" => @input, "from" => @to }
    end

    def pending_change = (open_change unless taken_back)

    def submit!(actor:, title: nil)
      return nil unless valid?

      RequestLock.hold(self) do
        stopped = taken_back&.lock!
        if stopped && !stopped.move_to_take_back?
          errors.add(:base, "Change ##{stopped.id} is running again.")
          raise ActiveRecord::Rollback
        end
        move = { "service" => @service_moved, "input" => @input, "from" => current.dig(@service_moved, @input), "to" => @to, "backup" => @backup_run&.id }
        file = { "name" => instance.name, "services" => services, "move" => move }
        names = services.keys
        stopped&.update!(state: "superseded") # one open change for each file
        ChangeRequest.propose!(root: instance.tenant, title: title.first(120), kind: "services", files: [ { "services" => file } ], actor:, audit: { "services" => [ names, names ], "move" => move })
                     .tap { stopped&.superseded!(by: _1, actor:) }
      end
    end

    private

    def moves?(role, input) = role == @service_moved && input == @input

    def open_change
      return @open_change if defined?(@open_change)

      @open_change = ServicesRequest.instance_method(:pending_change).bind_call(self)
    end

    def reset_checks
      super
      remove_instance_variable(:@open_change) if defined?(@open_change)
    end
  end
end
