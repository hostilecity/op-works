# Work under way at the top of the page of what it is about (UX-UNDER-WAY; the audit's first pattern, owner, 2026-12-27): one
# line, in the same form for a change, a reboot, a stop or start and maintenance.
module UnderWayHelper
  # How many changes under way a page has a line each for.
  LINES = 3

  # The changes under way of the instance on the page, newest first.
  def instance_changes_under_way = (@instance_changes_under_way ||= under_way_of(InstancesList.changes_under_way.fetch([ @instance.tenant, @instance.name ], [])))

  # Those of a tenant, its instances' too.
  def tenant_changes_under_way(tenant)
    @tenant_changes_under_way ||= under_way_of(ChangePage.for(ChangePage.in_group("in_progress").order(id: :desc).to_a).select { _1.tenants.include?(tenant.key) })
  end

  # How long it has gone on, or waited, which the page counts on by itself. Outside what is read out as it changes.
  def elapsed(since)
    seconds = [ (Time.current - since).round, 0 ].max
    tag.span(elapsed_words(seconds), data: { controller: "elapsed", elapsed_seconds_value: seconds, elapsed_words_value: true })
  end

  # As app/javascript/controllers/elapsed_controller.js has them.
  def elapsed_words(seconds)
    return "#{seconds} s" if seconds < 60

    hours, minutes = (seconds / 60).divmod(60)
    [ ("#{hours} h" if hours.positive?), ("#{minutes} min" if minutes.positive? || hours.zero?) ].compact.join(" ")
  end

  # After the time: how long such a run usually takes. Nothing while too few have run.
  def usually(run) = UsualTime.words(run)&.then { "usually #{_1}" }

  # Whether a run has waited for a minute because nothing starts now, which the Overview says why.
  def nothing_starts?(run) = run&.queued? && run.created_at < 1.minute.ago && needs_you_worker_down?

  # A button that has something read, checked or built (the audit's second pattern): while a run of it is on its way the
  # button itself says so, and is off until it ends. busy: its words then. icon: of the button, if it has one.
  def work_button(words, busy, url, running:, icon: nil, **)
    shown = running ? "#{busy}…" : words
    button_to(url, disabled: running.present?, "aria-busy": ("true" if running), **) { icon ? safe_join([ icon(icon, size: 17), shown ]) : shown }
  end

  # The run of a job type that is on its way on the instance of the page, or nil.
  def instance_work(job_type)
    @instance_work ||= Run.where(state: %w[queued running], root: @instance.tenant, job_type: INSTANCE_WORK).where("parameters->>'instance' = ?", @instance.name).order(:id).index_by(&:job_type)
    @instance_work[job_type]
  end
  INSTANCE_WORK = %w[service_check postgres_read backup_now backup_check restore_test].freeze

  def instance_working? = INSTANCE_WORK.any? { instance_work(_1) }

  private

  # Those that go on, not one that only waits for its instance to be on.
  def under_way_of(pages) = pages.reject(&:held?).map { ChangeUnderWay.new(_1) }
end
