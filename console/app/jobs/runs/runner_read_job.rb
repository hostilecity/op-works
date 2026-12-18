module Runs
  # A GitHub runner's state and jobs (SERVICE-TABS-RUNNER, FR-4.2), read-only: ansible/runner_read.yml on the VM for the
  # service's state, a running job (its Runner.Worker process and the runner's own "Running job" line), the runner's
  # registration, version and work folder; then GitHub's jobs API, with the GitHub integration's Actions read, for the
  # jobs this runner ran in the last week. Kept as the VM's RunnerRead. Every 5 minutes for each VM with the runner
  # (RunnerReadsJob), and by the tab's Refresh.
  class RunnerReadJob < RunJob
    include AnsibleWork

    job_type "runner_read"
    NEEDED = %w[github vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    MARKER = "OP_WORKS_RUNNER ".freeze
    READS_REPORTS = true
    ANSIBLE_TIMEOUT = 5.minutes
    RUNNING = /\A(?<at>[^:]+:\d\d:\d\dZ): Running job: (?<job>.+)\z/
    COMPLETED = /\A[^:]+:\d\d:\d\dZ: Job (?<job>.+) completed with result: \w+\z/

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        recap = playbook(log, workspace, host, {}, check: false, file: "runner_read.yml")
        if recap&.unreachable&.positive?
          RunnerRead.record!(tenant:, name:, run:, state: "unreachable")
          @unreachable = true
          raise Runs::Failure.new("check_failed", "#{name} couldn't be reached.")
        end
        raise Runs::Failure.new("check_failed", "The runner read didn't finish#{": #{recap.failed} failed" if recap}.") unless recap&.finished?

        vm = parse(reported(run), host, InstanceService.find_by(tenant:, name:)&.services.to_h["github_runner"].to_h)
        state = status(vm)
        github = jobs(run, log, tenant, name, vm)
        read = RunnerRead.record!(tenant:, name:, run:, state:, vm:, github:)
        summary = "#{state.capitalize}#{": #{vm['job']}" if state == 'busy' && vm['job']}. #{read.tally[:total]} jobs in the last 7 days.#{" #{read.jobs_note}" if read.jobs_note}"
        run.update_columns(summary:)
        log.console(summary)
      end
    rescue Runs::Ended
      raise # cancelled or recovered: not a finding about the runner
    rescue StandardError # a failure, or an error RunJob ends the run on: the tab says the last read failed
      RunnerRead.record!(tenant: run.root, name: run.parameters.fetch("instance"), run:, state: "failed") unless @unreachable
      raise
    end

    private

    def reported(run)
      message = play_messages(run, MARKER).last or raise Runs::Failure.new("error", "The play reported nothing.")
      report = JSON.parse(message.delete_prefix(MARKER))
      raise Runs::Failure.new("error", "The play's report isn't the shape runner_read.yml prints.") unless report.is_a?(Hash) && report["unit"].is_a?(String) && report["docker"].is_a?(String) && report.key?("registered")

      report
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape runner_read.yml prints.")
    end

    REPOSITORY = %r{\A[\w.-]{1,39}/[\w.-]{1,100}\z}
    SCANNED_KEPT = 3000
    LABEL = /\A[a-z][a-z0-9-]{0,62}\z/

    # The report as the tab reads it: only the fields it shows, each checked. Nothing here comes from a file in the
    # runner's folder, which a job can write. runner_name is the name the role registers the runner with (the host's
    # first label, roles/github_runner), so a job can't claim another runner's jobs on GitHub; the repository and labels
    # are main's, as the role registered them (it refuses to change a registered runner).
    def parse(report, host, inputs)
      unit = properties(report["unit"])
      repository = inputs["repository"].to_s
      { "service" => report["service"].to_s[/\Aactions\.runner\.[A-Za-z0-9._-]{1,200}\.service\z/], "registered" => report["registered"] == true,
        "load_state" => unit["LoadState"], "active_state" => unit["ActiveState"], "sub_state" => unit["SubState"],
        "active_since" => unix(unit["ActiveEnterTimestamp"]),
        "worker_seconds" => (report["worker_seconds"] if report["worker_seconds"].is_a?(Integer)), "job" => running_job(report),
        "runner_name" => host.split(".").first,
        "repository" => (repository if REPOSITORY.match?(repository)), "labels" => Array(inputs["labels"]).map(&:to_s).grep(LABEL).first(20),
        "version" => report["version"].to_s[/\A\d+(\.\d+){1,3}\z/], "user" => report["user"].to_s.first(32),
        "work_bytes" => bytes(report["work_bytes"]), "disk_used" => bytes(Array(report["disk"])[0]), "disk_size" => bytes(Array(report["disk"])[1]),
        "disk_limit" => (report["disk_limit"] if report["disk_limit"].is_a?(Integer)), "docker" => docker(properties(report["docker"]), report["docker_group"] == true) }
    end

    def partial_note(found)
      return "GitHub didn't answer for #{found[:errors].size} of the runs; the next read tries them again." if found[:errors].any?

      notes = []
      notes << "The week has more than #{Integrations::Github::RUN_PAGES * 100} workflow runs: only the newest #{Integrations::Github::RUN_PAGES * 100} are read." unless found[:listed_all]
      notes << "GitHub has more runs than one read covers: the next read goes on." unless found[:complete]
      notes.join(" ").presence
    end

    def properties(text) = text.to_s.lines.to_h { _1.chomp.split("=", 2) }.compact

    def unix(value) = value.to_s[/\A@(\d+)\z/, 1]&.then { Time.zone.at(_1.to_i).utc.iso8601 }

    def bytes(value) = value.is_a?(Integer) && value >= 0 ? value : nil

    # Docker as jobs see it: not_installed when its service isn't on the instance; not_for_jobs when it is but the runner's
    # user isn't in the docker group (the instance's services don't include docker, RUNNER-DOCKER-OPTIONAL); otherwise
    # its state.
    def docker(unit, group)
      return "not_installed" unless unit["LoadState"] == "loaded"
      return "not_for_jobs" unless group

      unit["ActiveState"] == "active" ? "active" : "inactive"
    end

    # The job the runner said it is running: its last "Running job" line, unless a "completed" line for it follows.
    def running_job(report)
      return nil unless report["worker_seconds"].is_a?(Integer)

      lines = Array(report["job_lines"]).map(&:to_s)
      last = lines.rindex { RUNNING.match?(_1) } or return nil
      job = lines[last][RUNNING, :job]
      lines[(last + 1)..].any? { _1[COMPLETED, :job] == job } ? nil : job.first(100)
    end

    def status(vm)
      return "offline" unless vm["service"] && vm["registered"] && vm["active_state"] == "active"

      vm["worker_seconds"] ? "busy" : "online"
    end

    # The runner's jobs from GitHub, added to the ones kept, or a note why they couldn't be read. Only the GitHub
    # integration's own repository can be read: its token is limited to it (NFR-1).
    def jobs(run, log, tenant, name, vm)
      repository = @integrations.fetch("github").settings.fetch("repository")
      return { jobs_note: "The runner isn't registered, so it has no jobs." } unless vm["registered"]
      unless vm["repository"].to_s.casecmp?(repository)
        return { jobs_note: "Jobs are read for #{repository} only, the GitHub integration's repository; this runner serves #{vm['repository'] || 'another'}." }
      end

      previous = RunnerRead.find_by(tenant:, name:)
      known = Array(previous&.scanned_runs)
      since = Time.current - RunnerRead::WINDOW
      found = Integrations::Github.new(repository:, token: @credentials.fetch("github"), beat: -> { run.beat! })
                                  .runner_jobs(runner: vm["runner_name"], since:, known:)
      found[:errors].each { log.console("GitHub: #{_1}") }
      # A run read again (in progress, or attempted again) replaces its jobs. When GitHub listed every run of the week,
      # a run it no longer lists is past it; past the pages one read lists, older runs' jobs stay until the week ends.
      run_id = ->(key) { key.to_s.split("/").first }
      read, seen = [ found[:read], found[:seen] ].map { _1.map(&run_id) }
      kept = Array(previous&.jobs).reject do |job|
        read.include?(run_id.(job["run"])) || (found[:listed_all] && seen.exclude?(run_id.(job["run"]))) ||
          (Time.zone.parse(job["started_at"].to_s) || Time.current) < since
      end
      jobs = (kept + found[:jobs]).uniq { _1["id"] }.sort_by { -(Time.zone.parse(_1["started_at"].to_s) || Time.current).to_f }.first(500)
      scanned = found[:listed_all] ? (known & found[:seen]) | found[:completed] : (known | found[:completed]).last(SCANNED_KEPT)
      { jobs:, scanned_runs: scanned, jobs_read_at: Time.current, jobs_note: partial_note(found) }
    rescue Runs::Failure => e
      log.console("GitHub's jobs couldn't be read: #{e.message}")
      { jobs_note: "GitHub's jobs couldn't be read: #{e.message}".first(300) }
    end
  end
end
