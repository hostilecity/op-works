# Where the latest move of an instance's service data stands (MOUNT-MOVE), for its Disks tab and PostgreSQL's: the backup
# taken first, its change, or how either failed. nil from .for when there is nothing to say. Read-only.
class DataMoveStatus
  STATES = { "proposing" => :proposing, "waiting_for_approval" => :waiting, "applying" => :applying, "failed" => :failed }.freeze

  # state: backing_up, proposing, waiting, applying or failed. change: nil while the backup it waits for runs, or failed.
  # run: that backup's.
  attr_reader :state, :change, :run

  def self.for(instance, changes:)
    change = changes.where(kind: "services", target_path: Generated::ServicesFile.path_for(instance.tenant, instance.name)).where("files #> '{0,services,move}' IS NOT NULL").order(:id).last
    run = Run.where(job_type: "backup_now", root: instance.tenant).where("parameters->>'instance' = ? AND parameters->>'move_to' IS NOT NULL", instance.name).order(:id).last
    # Not one of an earlier instance of its name, nor one from before a later move.
    after = [ change, ChangeRequest.creating_request(instance) ].compact.map(&:created_at).max
    run = nil if run && (run.succeeded? || run.cancelled? || (after && after > run.created_at))
    return new(state: run.finished? ? :failed : :backing_up, run:) if run

    state = STATES[change&.state] and new(state:, change:)
  end

  def initialize(state:, change: nil, run: nil)
    @state = state
    @change = change
    @run = run
  end

  def under_way? = state != :failed

  def failed? = !under_way?

  def applying? = state == :applying

  def page = (@page ||= DataMovePage.new(change, ChangeSteps.new(change).to_a) if change)

  def down? = applying? && page.down?

  # The volume it is on until it moved, and the one it goes to; nil for the system disk.
  def from = change&.data_move&.dig("from")

  def to = DataMovePage.disk(change ? change.data_move["to"] : run.parameters["move_to"].then { _1 unless _1 == MountMoveRequest::SYSTEM_DISK })
end
