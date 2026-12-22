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

  # Activity's address with only the parameters in use, so a view bookmarks short (P1-OVERVIEW).
  def activity_query_path(params)
    query = params.compact_blank.to_h { |key, value| [ key.to_s, value.to_s ] }
    query.empty? ? activity_path : "#{activity_path}?#{query.to_query}"
  end

  def run_duration(run)
    return "—" unless run.started_at

    duration_words(((run.finished_at || Time.current) - run.started_at).round)
  end

  def duration_words(seconds) = seconds < 60 ? "#{seconds}s" : "#{seconds / 60}m #{seconds % 60}s"
end
