# The GitHub runner tab (SERVICE-TABS-RUNNER, FR-4.2; mockup services-v3-runner.html): its status, jobs and restart, as
# RunnerRead and the runner's runs have them.
module RunnerHelper
  RESULTS = { "success" => [ "Succeeded", "" ], "failure" => [ "Failed", "bad" ], "cancelled" => [ "Cancelled", "off" ], "skipped" => [ "Skipped", "off" ],
              "timed_out" => [ "Timed out", "bad" ], "action_required" => [ "Action required", "warn" ] }.freeze

  # The latest run of job_type (runner_read or runner_restart) for the instance, or nil.
  def runner_run(instance, job_type)
    Run.where(job_type:, root: instance.tenant).where("parameters->>'instance' = ?", instance.name).order(:id).last
  end

  # [words, pill class, detail] for the Status tile.
  def runner_status(read)
    return [ "Not read yet", "off", "Read every #{RunnerRead::EVERY.in_minutes.to_i} minutes" ] unless read

    vm = read.vm
    case read.state
    when "online" then [ "Online", "", runner_since(vm) ]
    when "busy" then [ "Busy", "info", runner_since(vm) ]
    when "unreachable" then [ "Offline", "bad", "The instance couldn't be reached" ]
    when "failed" then [ "Not known", "warn", "The last read failed" ]
    else [ "Offline", "bad", runner_offline_reason(vm) ]
    end
  end

  def runner_since(vm) = vm["active_since"] && "Online since #{Time.zone.parse(vm['active_since']).utc.strftime('%-d %b')}"

  def runner_offline_reason(vm)
    return "The runner isn't installed" unless vm["service"]
    return "The runner isn't registered" unless vm["registered"]

    "Its service is #{vm['active_state'] || 'not known'}#{" (#{vm['sub_state']})" if vm['sub_state'].present? && vm['sub_state'] != vm['active_state']}"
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
    return [ job["status"].to_s.humanize.presence || "Not known", "off" ] unless job["status"] == "completed"

    RESULTS.fetch(job["conclusion"].to_s) { [ job["conclusion"].to_s.humanize.presence || "Not known", "off" ] }
  end

  def runner_took(job, now: Time.current)
    started = Time.zone.parse(job["started_at"].to_s) or return nil
    finished = Time.zone.parse(job["completed_at"].to_s) || (now if job["status"] == "in_progress")
    finished && runner_duration(finished - started)
  end

  def runner_finished(job)
    return "Started #{clock(Time.zone.parse(job['started_at'].to_s))}" if job["status"] == "in_progress"

    clock(Time.zone.parse(job["completed_at"].to_s)) || "—"
  end

  def runner_ref(job) = [ job["branch"].presence, job["sha"].to_s.first(7).presence ].compact.join(" @ ").presence || "—"

  # Docker as jobs see it: only some workflows need it, and the runner's role doesn't install it (RUNNER-DOCKER-OPTIONAL).
  # Jobs get it only on an instance whose services include docker, which puts the runner's user in the docker group.
  RUNNER_DOCKER = { "active" => "Available to jobs", "inactive" => "Installed, not running", "not_for_jobs" => "Installed, not available to jobs",
                    "not_installed" => "Not installed" }.freeze

  def runner_docker(vm) = RUNNER_DOCKER.fetch(vm["docker"].to_s, "Not known")

  # "24 GB" and "31% of the disk used; cleaned at 80%", as far as the read has them.
  def runner_disk(vm)
    used, size, limit = vm.values_at("disk_used", "disk_size", "disk_limit")
    return nil unless used && size&.positive?

    "#{(100.0 * used / size).round}% of the disk used#{"; cleaned at #{limit}%" if limit}"
  end
end
