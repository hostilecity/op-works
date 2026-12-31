# The Disks screen (VOLUME-DISKS; mockups instance-disks-overview.html, disks-states.html) and what an instance's Disks tab
# shows as it does: a disk's use and the services with data on it.
module DisksHelper
  # The day a disk fills. Said only of one that fills within weeks (SizeSample::ALERT_WITHIN), so without its year.
  def fills_on(time) = time.past? ? "today" : local_time_words(time, :day_month)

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

  # Whether deleting it is all an unattached volume is there for: its tenant is being deleted.
  def volume_only_goes?(volume) = (@roots_deleting ||= Tenants::Roots.deleting).include?(volume.tenant)

  # What there is: "1,120 GB on 31 disks, 540 GB of it used". The use is of those measured lately, said when some weren't.
  def disks_facts(rows)
    sizes = rows.filter_map { _1.system? ? _1.instance.disk_gb : _1.size_gb }
    return "No disks yet" if sizes.empty?

    attached = rows.select(&:instance)
    read = attached.select(&:current?)
    used = "#{number_with_delimiter((read.sum { _1.filesystem.latest.bytes } / 1.gigabyte.to_f).round)} GB"
    [ "#{number_with_delimiter(sizes.sum)} GB on #{pluralize(sizes.size, 'disk')}",
      ((read.size == attached.size ? "#{used} of it used" : "#{used} used on the #{read.size} measured") if read.any?) ].compact.join(", ")
  end

  # A disk's tile on its instance's tab: red when nearly full.
  def disk_tile(row) = list_tile(row.system? ? :disks : :volume, row.nearly_full? ? :red : :blu)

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

    row.filling? ? fills_on(at) : local_time_words(at, :month)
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
