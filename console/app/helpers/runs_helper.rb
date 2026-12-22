# How runs read on Activity and a run's page (P1-RUNS).
module RunsHelper
  STATES = {
    "queued" => [ :warn, "Queued" ], "running" => [ :warn, "Running" ], "waiting_for_approval" => [ :warn, "Waiting for approval" ],
    "succeeded" => [ :ok, "Succeeded" ], "failed" => [ :fail, "Failed" ], "cancelled" => [ :fail, "Cancelled" ]
  }.freeze

  def run_state(run) = status(STATES.fetch(run.state).first, run_state_words(run))

  def run_state_words(run)
    text = STATES.fetch(run.state).last
    run.failed? && run.failure_reason ? "#{text}: #{run.failure_reason.humanize(capitalize: false)}" : text
  end

  # A list's address with only the parameters in use, so a view bookmarks short (P1-OVERVIEW).
  def filtered_path(path, params)
    query = params.compact_blank.to_h { |key, value| [ key.to_s, value.to_s ] }
    query.empty? ? path : "#{path}?#{query.to_query}"
  end

  # Every run of one instance on Activity, its changes' included.
  def instance_runs_path(instance) = filtered_path(other_activity_path, show: RunList::EVERY, instance: "#{instance.tenant}/#{instance.name}")

  # A run's state as its page and Activity say it: [the pill's class, its words].
  STATUSES = { "queued" => [ "run", "Queued" ], "running" => [ "run", "Running" ], "waiting_for_approval" => [ "", "Waiting for approval" ], "succeeded" => [ "ok", "Done" ],
               "failed" => [ "bad", "Failed" ], "cancelled" => [ "off", "Cancelled" ] }.freeze

  # What a list's row says beside its title: a pill for what goes on or needs someone, and quieter for what ended.
  def row_status(kind, words, quiet: %w[ok off])
    tag.span(words, class: quiet.include?(kind) ? [ "acts-end", kind ] : [ "chg-pill", kind.presence ])
  end

  # A time in a list: the time today, Yesterday, or the day; whole on hover. Days are UTC, as every time is.
  def day_time(time)
    at = time.utc
    days = (Time.current.utc.to_date - at.to_date).to_i
    words = if days < 1 then at.strftime("%H:%M UTC") elsif days == 1 then "Yesterday" elsif at.year == Time.current.utc.year then at.strftime("%-d %b") else at.strftime("%-d %b %Y") end
    tag.time(words, datetime: at.iso8601, title: clock(at))
  end

  # "On schedule, 21 Dec 06:10 UTC", or by whom; when it started, else when it was queued.
  def run_started(run, title)
    at = clock(run.started_at || run.created_at)
    words = { "Schedule" => "On schedule", "Automatic" => "Started automatically" }.fetch(title.starter) { "Started by #{title.starter}" }
    "#{run.queued? ? words.sub('Started', 'Asked for') : words}, #{at}"
  end

  # A short result as [its words, what it has in brackets]: "Backups are current", "pg_dump, newest today". nil for one
  # that is long or has lines, which is shown as it is.
  def run_result(summary)
    said = summary.strip.delete_suffix(".")
    return if said.include?("\n") || said.length > 120

    said.match(/\A([^()]+) \(([^()]+)\)\z/)&.captures || [ said, nil ]
  end

  # Its tenant, linked while it has a page.
  def run_place(run)
    return if run.root.nil? || Tenants::Roots.system?(run.root)

    safe_join([ "tenant ", tenant_label(run.root, link: Tenant.current.exists?(key: run.root)) ])
  end

  def run_duration(run)
    return "—" unless run.started_at

    duration_words(((run.finished_at || Time.current) - run.started_at).round)
  end

  def duration_words(seconds) = seconds < 60 ? "#{seconds}s" : "#{seconds / 60}m #{seconds % 60}s"
end
