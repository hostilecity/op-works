# The GitHub runner tab (SERVICE-TABS-RUNNER, RUNNER-REGISTRATION-SCOPE, FR-4.2; mockup services-v3-runner-registered.html):
# its runners, jobs and restart, as RunnerRead and the runner's runs have them.
module RunnerHelper
  RESULTS = { "success" => [ "Succeeded", "" ], "failure" => [ "Failed", "bad" ], "cancelled" => [ "Cancelled", "off" ], "skipped" => [ "Skipped", "off" ],
              "timed_out" => [ "Timed out", "bad" ], "action_required" => [ "Action required", "warn" ] }.freeze

  # The latest run of job_type (runner_read or runner_restart) for the instance, or nil.
  def runner_run(instance, job_type)
    Run.where(job_type:, root: instance.tenant).where("parameters->>'instance' = ?", instance.name).order(:id).last
  end

  STATES = { "online" => [ "Online", "" ], "busy" => [ "Busy", "busy" ], "offline" => [ "Offline", "off" ] }.freeze

  # [words, dot class] for a runner's status.
  def runner_state(runner) = STATES.fetch(runner["status"])

  # "2 busy, 1 online": how many runners are in each status.
  def runner_counts(runners)
    counts = runners.map { _1["status"] }.tally
    %w[busy online offline].filter_map { "#{counts[_1]} #{_1}" if counts[_1] }.join(", ").presence || "None on the instance"
  end

  # A busy runner's job: GitHub's workflow / job and repository when GitHub lists it, else the job's name the runner
  # logged; nil when none runs.
  def runner_current(runner)
    return nil unless runner["status"] == "busy"

    github = runner["github"]
    return { name: "#{github['workflow']} / #{github['name']}", repository: github["repository"].presence } if github

    { name: runner["job"] || "A job", repository: nil }
  end

  # "3 min", "6 min 40 s", "2 h 5 min", "40 s".
  def runner_duration(seconds)
    return nil unless seconds

    seconds = seconds.to_i
    return "#{seconds} s" if seconds < 60
    return "#{seconds / 3600} h #{(seconds % 3600) / 60} min" if seconds >= 3600

    "#{seconds / 60} min#{" #{seconds % 60} s" if (seconds % 60).positive? && seconds < 600}"
  end

  # [words, pill class] for a job's Result.
  def runner_result(job)
    return [ "Running", "info" ] if job["status"] == "in_progress"
    return [ job["status"].to_s.humanize.presence || "Unknown", "off" ] unless job["status"] == "completed"

    RESULTS.fetch(job["conclusion"].to_s) { [ job["conclusion"].to_s.humanize.presence || "Unknown", "off" ] }
  end

  def runner_took(job, now: Time.current)
    started = Time.zone.parse(job["started_at"].to_s) or return nil
    finished = Time.zone.parse(job["completed_at"].to_s) || (now if job["status"] == "in_progress")
    finished && runner_duration(finished - started)
  end

  def runner_finished(job)
    return with_times("Started %s", local_time(Time.zone.parse(job["started_at"].to_s))) if job["status"] == "in_progress"

    local_time(Time.zone.parse(job["completed_at"].to_s)) || "—"
  end


  # Docker as jobs see it: only some workflows need it, and the runner's role doesn't install it (RUNNER-DOCKER-OPTIONAL).
  # Jobs get it only on an instance whose services include docker, which puts the runner's user in the docker group.
  RUNNER_DOCKER = { "active" => "Available to jobs", "inactive" => "Installed, not running", "not_for_jobs" => "Installed, not available to jobs",
                    "not_installed" => "Not installed" }.freeze

  def runner_docker(vm) = RUNNER_DOCKER.fetch(vm["docker"].to_s, "Unknown")

  # "31% of the disk; cleaned at 80%", as far as the read has it.
  def runner_disk(vm)
    used, size, limit = vm.values_at("disk_used", "disk_size", "disk_limit")
    return nil unless used && size&.positive?

    "#{(100.0 * used / size).round}% of the disk#{"; cleaned at #{limit}%" if limit}"
  end
end
