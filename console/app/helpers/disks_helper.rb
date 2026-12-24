# The Disks screen (VOLUME-DISKS; mockups instance-disks-overview.html, disks-states.html) and what an instance's Disks tab
# shows as it does: a disk's use and the services with data on it.
module DisksHelper
  # The day a disk fills. Said only of one that fills within weeks (SizeSample::ALERT_WITHIN), so without its year.
  def fills_on(time) = time.past? ? "today" : time.utc.strftime("%-d %B")

  # The Use cell: a bar and its percent, then how much of the disk is used, or when it fills when that is soon. Amber from
  # 80%, as the Disk signal.
  def disk_use(row)
    fs = row.filesystem
    return tag.span("Not measured yet", class: "hint text-xs") unless fs

    percent = row.percent
    level = row.filling? ? :fail : (:warn if percent >= 80)
    words = row.filling? ? "#{percent}% · Fills by #{fills_on(fs.full_at)}" : "#{percent}% · #{number_to_human_size(fs.latest.bytes)} of #{number_to_human_size(fs.latest.capacity)}"
    bar = tag.svg(role: "img", "aria-label": "#{percent}% used", class: "disk-bar", width: "100%", height: 6) do
      tag.rect(x: 0, y: 0, width: "100%", height: 6, rx: 3, class: "fill-line-soft") +
        tag.rect(x: 0, y: 0, width: "#{percent.clamp(0, 100)}%", height: 6, rx: 3, class: { fail: "fill-fail", warn: "fill-warn" }.fetch(level, "fill-primary"))
    end
    safe_join([ bar, tag.span(words, class: { fail: "text-xs text-fail", warn: "text-xs text-warn-text" }.fetch(level, "hint text-xs")) ])
  end

  # A volume row's Use cell when it has no sample: unattached, or its change not applied yet. A volume being grown or
  # deleted keeps its use until the change is applied.
  def volume_use(row)
    return tag.span("Not there yet", class: "hint text-xs") if %w[adding attaching].include?(row.state)
    return tag.span("Not mounted", class: "hint text-xs") unless row.attached?

    disk_use(row)
  end

  # The waiting state's pill (mockup disks-states.html, "Changes waiting").
  VOLUME_STATES = { "adding" => "Adding", "attaching" => "Attaching", "growing" => "Growing", "detaching" => "Detaching", "deleting" => "Deleting" }.freeze

  def change_link(change) = link_to(change.pr_number ? "Pull request ##{change.pr_number}" : "Change ##{change.id}", change_request_path(change), class: "text-primary text-xs")

  # The instance a failed volumes run was for, while it's current, for its page's Retry.
  def volumes_retry(run)
    return unless run.job_type == "volumes" && run.failed?

    InstanceNames.new.instance_of(run)
  end

  # The instance a failed run of the system disk's step was for (SYSTEM-DISK-GROW), as above.
  def system_disk_retry(run) = (InstanceNames.new.instance_of(run) if run.job_type == "system_disk" && run.failed?)

  # A failed volumes run's rebuild (VOLUME-REBUILD), which its Retry carries (InstancesController#rebuild_volumes), or nil.
  def volumes_retry_rebuild(run) = run.parameters["change_request"]&.then { ChangeRequest.find_by(id: _1) }

  # Where an unattached volume came from: an instance it was detached from, which may still be there, or a retired one's.
  def volume_from(volume)
    name = volume.volumes_file
    @current_instances ||= Instance.current.pluck(:tenant, :name).to_set
    there = @current_instances.include?([ volume.tenant, name ]) || ChangeRequest.renamed_away(name)
    "#{name}#{', retired' unless there}"
  end

  # What there is: "1.1 TB on 31 disks, 540 GB of it used". The use is of those measured lately, said when some weren't.
  def disks_facts(rows)
    sizes = rows.filter_map { _1.system? ? _1.instance.disk_gb : _1.size_gb }
    return "No disks yet" if sizes.empty?

    attached = rows.select(&:instance)
    read = attached.select(&:current?)
    used = number_to_human_size(read.sum { _1.filesystem.latest.bytes })
    [ "#{number_to_human_size(sizes.sum.gigabytes)} on #{pluralize(sizes.size, 'disk')}",
      ((read.size == attached.size ? "#{used} of it used" : "#{used} used on the #{read.size} measured") if read.any?) ].compact.join(", ")
  end

  # A disk's tile: red when nearly full, grey for one no instance has.
  def disk_tile(row) = list_tile(row.system? ? :disks : :volume, row.instance.nil? ? :gry : (row.nearly_full? ? :red : :blu))

  # A bar of a disk's use and, under it, how much of what is used, or why there is none.
  def disk_bar(row)
    return tag.span(%w[adding attaching].include?(row.state) ? "Not there yet" : "Not in use", class: "none") if !row.system? && (row.instance.nil? || %w[adding attaching].include?(row.state))
    return tag.span("Not measured yet", class: "none") unless row.filesystem

    words = "#{used_of(row.filesystem.latest)}#{", #{time_ago_in_words(row.filesystem.latest.taken_at)} ago" unless row.current?}"
    fill_bar(row.percent, level: (:hot if row.nearly_full?), named: row.system? ? "System disk" : row.name) + tag.small(words)
  end

  # When it is full at the rate it grows: a day when that is soon, else a month. Nothing while there is too little to tell.
  def disk_full_by(row)
    return if row.instance.nil? || !row.current? || row.filesystem.days < 7

    at = row.filesystem.full_at
    return "Not soon" if at.nil? || at > 1.year.from_now

    row.filling? ? fills_on(at) : at.utc.strftime("%B %Y")
  end

  # The Disks screen with these filters and changes.
  def disks_list_path(filters, **changes) = disks_path(filters.merge(changes).compact)

  private

  # "37.6 of 40 GB", or "900 MB of 40 GB".
  def used_of(sample)
    used, all = [ sample.bytes, sample.capacity ].map { number_to_human_size(_1) }
    used.split.last == all.split.last ? "#{used.split.first} of #{all}" : "#{used} of #{all}"
  end
end
