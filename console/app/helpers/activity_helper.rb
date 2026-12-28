# Activity's lists (NEW-LOOK, FR-1.4; mockup activity-v3.html): changes, and the runs beside them, by the day they started.
module ActivityHelper
  # A row's tile, by its status.
  TILES = { ok: :grn, wait: :blu, run: :blu, held: :blu, off: :gry, bad: :red }.freeze

  # "2 changes need you", whatever the list is filtered to: those to approve and those that didn't finish, as the bell has them.
  def activity_facts
    waiting = needs_you.groups.select { _1.key.in?(%w[wait apply]) }.sum { _1.items.size }
    waiting.zero? ? "Nothing needs you" : "#{pluralize(waiting, 'change')} #{waiting == 1 ? 'needs' : 'need'} you"
  end

  # The list with its filters and these.
  def activity_list_path(list, **changes) = filtered_path(url_for(only_path: true), list.filter_params.merge(changes))

  # Records by day, in the order given: [[the day's words, its records]]. Days are the reader's.
  def by_day(records) = records.group_by { local(yield(_1)).to_date }.map { |day, all| [ day_heading(day), all ] }

  def day_heading(day, today = local(Time.current).to_date)
    return "Today" if day == today
    return "Yesterday" if day == today - 1

    "#{Date::DAYNAMES[day.wday]}, #{day.day} #{Date::MONTHNAMES[day.month]}#{" #{day.year}" unless day.year == today.year}"
  end

  # The time of day under its heading; whole on hover.
  def time_of_day(time) = local_time(time, :clock)

  # Who asked, without the mail address's domain; whole on hover.
  def person(label)
    name = label.to_s[/\A[^@\s]+(?=@)/]
    name ? tag.span(name, title: label) : label.to_s
  end

  # A change's icon, by what it is about (ChangeList::TYPES).
  CHANGE_ICONS = { "instances" => :instances, "disks" => :disks, "services" => :services, "access" => :shield, "tenants" => :tenants }.freeze

  def change_icon(change)
    return :up if change.kind == "resize" && !ChangeList.system_disk?(change)

    CHANGE_ICONS.fetch(ChangeList.type_of(change))
  end

  # The kind of a change's status in a list (ListsHelper#list_status), for each its page has.
  CHANGE_KINDS = { "" => :wait, "run" => :run, "held" => :held, "bad" => :bad, "ok" => :ok, "off" => :off }.freeze

  def change_kind(page) = CHANGE_KINDS.fetch(page.status.first)

  # A change's status in the list: [the mark's kind, its words, what goes under them or nil]. Its page's own (ChangePage),
  # with the step it is on, or what went wrong, under it.
  def change_row_status(page)
    kind, words = page.status
    case kind
    when "" then [ :wait, "Approve it", nil ]
    when "run" then [ :run, "Under way", page.steps.doing || (words unless words == "In progress") ]
    when "bad" then [ :bad, "Didn't finish", (page.headline == "#{page.title.now} didn't finish" || !page.retitled? ? "See why" : page.headline) ]
    else [ change_kind(page), words, nil ]
    end
  end

  RUN_MARKS = { "queued" => :run, "running" => :run, "waiting_for_approval" => :wait, "succeeded" => :ok, "failed" => :bad, "cancelled" => :off }.freeze

  # A run's, the same; what came of it is under its title.
  def run_row_status(run)
    words = run.failed? ? "Didn't finish" : RunsHelper::STATUSES.fetch(run.state).last
    [ RUN_MARKS.fetch(run.state), words, (run_duration(run) if run.started_at) ]
  end

  # What a run is about: an instance, its backups, an image, a tenant or the console's own upkeep.
  RUN_ICONS = {
    "image_build" => :images, "size_check" => :disks, "volumes" => :disks, "old_copy" => :disks, "tenant_assign" => :tenants, "tenant_unassign" => :tenants, "integration_check" => :settings, "repository_read" => :settings, "alias_sync" => :shield, "ssh_keys" => :key, "ssh_keys_read" => :key, "ssh_keys_remove" => :key,
    "plan" => :refresh, "pull_reconcile" => :branch, "pull_close" => :branch
  }.freeze

  def run_icon(run) = RUN_ICONS.fetch(run.job_type) { run.parameters.key?("instance") ? :instances : :activity }
end
