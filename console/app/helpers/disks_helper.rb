# The Disks screen (VOLUME-DISKS; mockups disks.html, disks-states.html): a row per disk, system disks and volumes, with
# its use, read from the daily size check's filesystem samples by mount point.
module DisksHelper
  # An instance's system disk: its size as vSphere reports it, mounted at /, with the series of its root filesystem, or
  # nil before the first sample.
  DiskRow = Data.define(:instance, :filesystem) do
    def mount = "/"

    # Expected to fill within the alert's window at its 90-day rate (AC-5.4).
    def filling? = filesystem&.full_at.present? && filesystem.full_at < Time.current + SizeSample::ALERT_WITHIN
  end

  def system_disk_row(instance, filesystems)
    DiskRow.new(instance:, filesystem: mounted(filesystems, "/"))
  end

  # A volume (VOLUME-DISKS, ADR 0017): attached to instance, or unattached (instance nil, volume.volumes_file naming the
  # retired instance it was on), with its filesystem at /srv/<name>. state: nil, or "adding" or "attaching" while its
  # change (change) is open, before its apply; such a row has no volume yet, or the unattached one it takes. "growing" or
  # "deleting": the volume's own Grow or Delete is open. size_gb: the
  # size shown, vSphere's when known. stale: Terraform's state records another size (VOLUMES-SPIKE quirk 1).
  VolumeRow = Data.define(:name, :instance, :volume, :size_gb, :filesystem, :state, :change) do
    def mount = "/srv/#{name}"

    def attached? = instance.present?

    def stale? = volume&.stale? || false

    def filling? = filesystem&.full_at.present? && filesystem.full_at < Time.current + SizeSample::ALERT_WITHIN
  end

  def volume_row(volume, instance, filesystems)
    VolumeRow.new(name: volume.name, instance:, volume:, size_gb: volume.size_gb, filesystem: instance && mounted(filesystems, volume.mount), state: nil, change: nil)
  end

  # The filesystem sampled at mount with a capacity, or nil before the first sample.
  def mounted(filesystems, mount) = filesystems.find { _1.subject == mount && _1.latest.capacity.to_i.positive? }

  # A volume row's Use cell when it has no sample: unattached, or its change not applied yet. A volume being grown or
  # deleted keeps its use until the change is applied.
  def volume_use(row)
    return tag.span("Not applied yet", class: "hint text-xs") if %w[adding attaching].include?(row.state)
    return tag.span("Not mounted", class: "hint text-xs") unless row.attached?

    disk_use(row)
  end

  # The waiting state's pill (mockup disks-states.html, "Changes waiting").
  # The Service data column (VOLUME-ROLES): a chip per service path on the disk, or None.
  def service_data(labels)
    return tag.span("None", class: "hint text-xs") if labels.empty?

    safe_join(labels.map { tag.span(_1, class: "chip") }, " ")
  end

  VOLUME_STATES = { "adding" => "Adding", "attaching" => "Attaching", "growing" => "Growing", "deleting" => "Deleting" }.freeze

  def change_link(change) = link_to(change.pr_number ? "Pull request ##{change.pr_number}" : "Change ##{change.id}", change_request_path(change), class: "text-primary text-xs")

  # The Use cell: a bar and its percent, then how much of the disk is used, or when it fills when that is soon.
  def disk_use(row)
    fs = row.filesystem
    return tag.span("Not measured yet", class: "hint text-xs") unless fs

    percent = (fs.latest.bytes * 100.0 / fs.latest.capacity).round
    words = row.filling? ? "#{percent}% · Fills by #{fs.full_at.utc.to_date.to_fs(:long)}" : "#{percent}% · #{number_to_human_size(fs.latest.bytes)} of #{number_to_human_size(fs.latest.capacity)}"
    bar = tag.svg(role: "img", "aria-label": "#{percent}% used", class: "disk-bar", width: "100%", height: 6) do
      tag.rect(x: 0, y: 0, width: "100%", height: 6, rx: 3, class: "fill-line-soft") +
        tag.rect(x: 0, y: 0, width: "#{percent.clamp(0, 100)}%", height: 6, rx: 3, class: row.filling? ? "fill-fail" : "fill-primary")
    end
    safe_join([ bar, tag.span(words, class: row.filling? ? "text-xs text-fail" : "hint text-xs") ])
  end

  # The instance a failed volumes run was for, while it's current, for its page's Retry.
  def volumes_retry(run)
    return unless run.job_type == "volumes" && run.failed?

    Instance.current.find_by(tenant: run.root, name: run.parameters["instance"])
  end

  # A failed volumes run's rebuild (VOLUME-REBUILD), which its Retry carries (InstancesController#rebuild_volumes), or nil.
  def volumes_retry_rebuild(run) = run.parameters["change_request"]&.then { ChangeRequest.find_by(id: _1) }

  # The Disks screen with these filters and changes.
  def disks_list_path(filters, **changes) = disks_path(filters.merge(changes).compact)
end
