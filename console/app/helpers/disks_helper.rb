# The Disks screen (VOLUME-DISKS; mockups disks.html, disks-states.html): a row per disk with its use, read from the
# daily size check's filesystem samples by mount point.
module DisksHelper
  # An instance's system disk: its size as vSphere reports it, mounted at /, with the series of its root filesystem, or
  # nil before the first sample.
  DiskRow = Data.define(:instance, :filesystem) do
    def mount = "/"

    # Expected to fill within the alert's window at its 90-day rate (AC-5.4).
    def filling? = filesystem&.full_at.present? && filesystem.full_at < Time.current + SizeSample::ALERT_WITHIN
  end

  def system_disk_row(instance, filesystems)
    DiskRow.new(instance:, filesystem: filesystems.find { _1.subject == "/" && _1.latest.capacity.to_i.positive? })
  end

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

  # The Disks screen with these filters and changes.
  def disks_list_path(filters, **changes) = disks_path(filters.merge(changes).compact)
end
