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

  # A time in a list: the time today, Yesterday, or the day; whole on hover. Days are the reader's.
  def day_time(time)
    case days_ago(time)
    when ..0 then local_time(time, :clock)
    when 1 then time_element(time, "Yesterday")
    else local_time(time, local(time).year == local(Time.current).year ? :date : :full_date)
    end
  end

  # "On schedule, 21 Dec 06:10", or by whom; when it started, else when it was queued.
  def run_started(run, title)
    words = { "Schedule" => "On schedule", "Automatic" => "Started automatically" }.fetch(title.starter) { "Started by #{title.starter}" }
    with_times("%s, %s", run.queued? ? words.sub("Started", "Asked for") : words, local_time(run.started_at || run.created_at))
  end

  # A short result as [its words, what it has in brackets]: "Backups are current", "pg_dump, newest today". nil for one
  # that is long or has lines, which is shown as it is.
  def run_result(summary)
    said = summary.strip.delete_suffix(".")
    return if said.include?("\n") || said.length > 120

    said.match(/\A([^()]+) \(([^()]+)\)\z/)&.captures || [ said, nil ]
  end

  # The instance a run is about and its tenant, each linked while it has a page.
  def run_place(run)
    return if run.root.nil? || Tenants::Roots.system?(run.root)

    instance = run_instance(run)
    tenant = tenant_label(run.root, link: Tenant.current.exists?(key: run.root))
    safe_join(instance ? [ link_to(instance.name, run_instance_path(run, instance)), " in ", tenant ] : [ "tenant ", tenant ])
  end

  # The instance it is about, under the name it has now, or nil: maintenance's is the app's, not the tunnel's it runs on.
  def run_instance(run)
    name = run.job_type == "maintenance" ? run.parameters["app"] : run.parameters["instance"]
    Instance.current.find_by(name: InstanceNames.new.current(name, since: run.created_at)) if name
  end

  # The tab where the instance's page shows what a run did.
  RUN_TABS = { "service_check" => "services", "service_install" => "services", "size_check" => "disks", "volumes" => "disks", "system_disk" => "disks", "old_copy" => "disks", "docker_read" => "docker", "docker_prune" => "docker",
               "services_restart" => "docker", "runner_read" => "github_runner", "runner_restart" => "github_runner", "tunnel_read" => ServiceCatalog::TUNNEL,
               **%w[backup_check backup_now restore_test restore postgres_read postgres_maintenance postgres_upgrade].index_with("postgres") }.freeze

  def run_instance_path(run, instance) = instance_path(instance, tab: RUN_TABS[run.job_type])

  # Where a run's page leads back to: its change, else its instance, else the list it is in.
  def run_back(run, change)
    return [ "Change ##{change.id}", change_request_path(change) ] if change

    instance = run_instance(run)
    instance ? [ instance.name, run_instance_path(run, instance) ] : [ "Checks and backups", other_activity_path ]
  end

  def run_duration(run)
    return "—" unless run.started_at

    duration_words(((run.finished_at || Time.current) - run.started_at).round)
  end

  def duration_words(seconds) = seconds < 60 ? "#{seconds}s" : "#{seconds / 60}m #{seconds % 60}s"
end
