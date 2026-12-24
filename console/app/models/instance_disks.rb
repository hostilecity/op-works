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

  delegate :rows, :data, :ungrown?, to: :@list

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

  def under_way? = system_disk.state == :growing || rows.any? { status(_1)&.under_way? }

  # Its tenant's unattached volumes, but those an open change has: what Attach volume offers.
  def attachable
    @attachable ||= Volume.unattached.where(tenant: instance.tenant).where.not(volumes_file: nil).order(:name, :path).to_a
                          .group_by(&:volumes_file).reject { |file, _| ChangeRequest.pending_volumes_file(instance.tenant, file) }.values.flatten.sort_by { [ _1.name, _1.path ] }
  end

  private

  def standing(change) = change && @settings.standing(ACTIONS.fetch(change.kind), change)
end
