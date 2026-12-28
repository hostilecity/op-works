# An instance's Disks tab (INSTANCE-DISKS-TAB; mockups instance-disks*.html): its disks (DiskList), where each one's
# change stands, and the volumes of its tenant it could take. A change under way or failed is read as the Settings tab
# reads its own (InstanceSettings). Read-only: the requests decide what can be done, again when a form is posted.
class InstanceDisks
  # What each kind of change does to a disk.
  ACTIONS = { "volume_add" => :add, "volume_attach" => :attach, "volume_grow" => :grow, "volume_detach" => :detach, "volume_delete" => :delete }.freeze

  attr_reader :instance

  def initialize(instance:, settings:)
    @instance = instance
    @settings = settings
    @list = DiskList.new([ instance ])
  end

  delegate :rows, :held, :ungrown?, to: :@list

  def measured_at = rows.filter_map { _1.filesystem&.latest&.taken_at }.max

  # A row's change under way, or its latest Grow or Detach when that failed; nil when there is nothing to say.
  def status(row)
    return @settings.status(:grow) if row.system?
    return standing(row.change) if row.change

    standing(@settings.changes.where(kind: %w[volume_grow volume_detach], volume_path: row.volume.path, target_path: instance.instance_file).order(:id).last)
  end

  # The latest Add or Attach that failed with nothing changed: there is no disk to say it on.
  def failed_add
    return @failed_add if defined?(@failed_add)

    latest = standing(@settings.changes.where(kind: ChangeRequest::VOLUME_KINDS, root: instance.tenant, target_path: instance.instance_file).order(:id).last)
    @failed_add = (latest if latest&.unchanged?)
  end

  # Its root filesystem, after its system disk grew (SYSTEM-DISK-GROW).
  def system_disk = (@system_disk ||= SystemDisk.new(instance))

  # Where the latest move of its service data stands (MOUNT-MOVE), or nil.
  def data_move
    return @data_move if defined?(@data_move)

    @data_move = DataMoveStatus.for(instance, changes: @settings.changes)
  end

  # The old copies on a disk, each with the run that removes it, when one is under way or failed.
  # change: the one whose move kept it, or a FoundCopy, which none did.
  OldCopy = Data.define(:change, :run) do
    delegate :id, to: :change

    # On the page and in its address: a found one's number may be a change's of another console.
    def key = change.is_a?(FoundCopy) ? "found_#{id}" : id.to_s

    def kept_at = change.is_a?(FoundCopy) ? change.kept_at : change.data_move.dig("moved", "at")&.then { Time.iso8601(_1) } || change.updated_at

    def bytes = change.data_move.dig("kept", "bytes")

    def name = "Old copy of #{DataMovePage.new(change, []).data}"

    def removing? = run.present? && !run.finished?

    def failed? = run&.failed? || false

    # Why the instance didn't remove it, in its own words.
    def why = run.why&.sentence || run.failure_said || "It wasn't removed."
  end

  def old_copies(row)
    return [] if !row.system? && row.volume.nil?

    all_old_copies.select { _1.change.data_move["from"] == (row.name unless row.system?) }
  end

  # The disk PostgreSQL's data is on, in words, or nil when there is none.
  def data_on = rows.find { |row| held(row).any? { MountMoveRequest::MOVABLE.key?(_1.role) && _1.placed } }&.then { DataMovePage.disk(_1.system? ? nil : _1.name) }

  def all_old_copies
    @all_old_copies ||= ChangeRequest.kept_copies(instance).map do |change|
      runs = Run.where(job_type: "old_copy", root: change.root)
      runs = change.is_a?(FoundCopy) ? runs.where("parameters->>'found_copy' = ? AND parameters->>'instance' = ?", change.id.to_s, instance.name) : runs.where("parameters->>'change_request' = ?", change.id.to_s)
      OldCopy.new(change:, run: runs.order(:id).last)
    end
  end

  def under_way? = data_move&.under_way? || all_old_copies.any?(&:removing?) || system_disk.state == :growing || rows.any? { status(_1)&.under_way? }

  # Its tenant's unattached volumes, but those an open change has: what Attach volume offers.
  def attachable
    @attachable ||= Volume.unattached.where(tenant: instance.tenant).where.not(volumes_file: nil).order(:name, :path).to_a
                          .group_by(&:volumes_file).reject { |file, _| ChangeRequest.pending_volumes_file(instance.tenant, file) }.values.flatten.sort_by { [ _1.name, _1.path ] }
  end

  private

  def standing(change) = change && @settings.standing(ACTIONS.fetch(change.kind), change)
end
