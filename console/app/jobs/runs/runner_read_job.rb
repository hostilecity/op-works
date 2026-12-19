module Runs
  # A GitHub runner install's state and jobs (SERVICE-TABS-RUNNER, RUNNER-REGISTRATION-SCOPE, FR-4.2), read-only:
  # ansible/runner_read.yml on the VM for every runner of the install (its service's state, a running job from its
  # Runner.Worker process and its own "Running job" line, its registration), their version and work folders; then
  # GitHub's jobs API for the jobs the install's runners ran in the last week, with an installation token of the GitHub
  # App narrowed to Actions and Metadata, read only: the one repository's workflow runs, or those of every repository
  # the installation sees in the organization, each job with its repository and runner. Kept as the VM's RunnerRead.
  # Every 5 minutes for each VM with the runner (RunnerReadsJob), and by the tab's Refresh.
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
    # An organization's repositories read in one go, and the workflow runs whose jobs one read asks for, across them.
    MAX_REPOSITORIES = 50
    MAX_READS = 40
    # The most runners an install has (the catalog entry's max for runners): only their names are kept.
    MAX_RUNNERS = 20

    # The GitHub App's key too, when it is set up: the jobs are read with it. Without it the instance is still read.
    def secrets_for(run)
      found = super
      integration = Integrations::GithubApp.integration
      return found unless integration.set_up?

      credential = integration.credential
      @app = Integrations::GithubApp.new(settings: integration.settings, key: credential, beat: -> { run.beat! }, on_token: ->(token) { @log.add_secret("github_app_token", token) })
      found.merge(Integrations::Checks::GithubApp.secrets(credential, "github_app_key"))
    rescue CredentialBox::Unreadable, CredentialBox::NoKey, Runs::Failure
      found
    end

    def execute(run, log)
      @log = log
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

        vm = parse(reported(run), name, InstanceService.find_by(tenant:, name:)&.services.to_h[ServiceCatalog::RUNNER].to_h)
        state = RunnerRead.state_of(vm)
        github = jobs(run, log, tenant, name, vm)
        read = RunnerRead.record!(tenant:, name:, run:, state:, vm:, github:)
        busy = read.runners.count { _1["status"] == "busy" }
        summary = "#{state.capitalize}: #{read.runners.size} #{read.runners.one? ? 'runner' : 'runners'}, #{busy} busy. #{read.tally[:total]} jobs in the last 7 days." \
                  "#{" #{read.jobs_note}" if read.jobs_note}"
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
      raise Runs::Failure.new("error", "The play's report isn't the shape runner_read.yml prints.") unless report.is_a?(Hash) && report["runners"].is_a?(Array) && report["docker"].is_a?(String)

      report
    rescue JSON::ParserError
      raise Runs::Failure.new("error", "The play's report isn't the shape runner_read.yml prints.")
    end

    SCANNED_KEPT = 3000
    LABEL = /\A[a-z][a-z0-9-]{0,62}\z/
    SERVICE = /\Aactions\.runner\.[A-Za-z0-9._-]{1,200}\.service\z/

    # The report as the tab reads it: only the fields it shows, each checked. Nothing here comes from a file in a
    # runner's folder, which a job can write. Each runner's name is the role's, <instance>-<n>, and only those names are
    # kept, so a job can't claim another runner's jobs on GitHub; the target, count and labels are main's, as the role
    # registered them.
    def parse(report, name, inputs)
      names = RunnerTarget.names(name, MAX_RUNNERS)
      runners = report["runners"].select { _1.is_a?(Hash) && names.include?(_1["name"]) }.map { runner(_1) }
      { "runners" => runners, "others" => Array(report["others"]).map(&:to_s).grep(/\Aactions\.runner\./).first(10).map { _1.first(200) },
        "target" => RunnerTarget.parse(inputs["target"])&.to_s, "count" => (inputs["runners"] if inputs["runners"].is_a?(Integer)),
        "labels" => Array(inputs["labels"]).map(&:to_s).grep(LABEL).first(20),
        "version" => report["version"].to_s[/\A\d+(\.\d+){1,3}\z/], "user" => report["user"].to_s.first(32),
        "work_bytes" => bytes(report["work_bytes"]), "disk_used" => bytes(Array(report["disk"])[0]), "disk_size" => bytes(Array(report["disk"])[1]),
        "disk_limit" => (report["disk_limit"] if report["disk_limit"].is_a?(Integer)), "docker" => docker(properties(report["docker"]), report["docker_group"] == true) }
    end

    def runner(found)
      unit = properties(found["unit"])
      { "name" => found["name"], "service" => found["service"].to_s[SERVICE], "registered" => found["registered"] == true,
        "active_state" => unit["ActiveState"], "sub_state" => unit["SubState"], "active_since" => unix(unit["ActiveEnterTimestamp"]),
        "worker_seconds" => (found["worker_seconds"] if found["worker_seconds"].is_a?(Integer)), "job" => running_job(found) }
    end

    def partial_note(found)
      return "GitHub didn't answer for #{found[:errors].size} of the runs; the next read tries them again." if found[:errors].any?

      notes = []
      notes << "A repository has more than #{Integrations::Github::RUN_PAGES * 100} workflow runs this week: only the newest are read." unless found[:listed_all]
      notes << "GitHub has more runs than one read covers: the next read goes on." unless found[:complete]
      notes << "Only #{MAX_REPOSITORIES} of the organization's repositories are read." if found[:repositories_cut]
      notes.join(" ").presence
    end

    def properties(text) = text.to_s.lines.to_h { _1.chomp.split("=", 2) }.compact

    def unix(value) = value.to_s[/\A@(\d+)\z/, 1]&.then { Time.zone.at(_1.to_i).utc.iso8601 }

    def bytes(value) = value.is_a?(Integer) && value >= 0 ? value : nil

    # Docker as jobs see it: not_installed when its service isn't on the instance; not_for_jobs when it is but the runners'
    # user isn't in the docker group (the instance's services don't include docker, RUNNER-DOCKER-OPTIONAL); otherwise
    # its state.
    def docker(unit, group)
      return "not_installed" unless unit["LoadState"] == "loaded"
      return "not_for_jobs" unless group

      unit["ActiveState"] == "active" ? "active" : "inactive"
    end

    # The job a runner said it is running: its last "Running job" line, unless a "completed" line for it follows.
    def running_job(found)
      return nil unless found["worker_seconds"].is_a?(Integer)

      lines = Array(found["job_lines"]).map(&:to_s)
      last = lines.rindex { RUNNING.match?(_1) } or return nil
      job = lines[last][RUNNING, :job]
      lines[(last + 1)..].any? { _1[COMPLETED, :job] == job } ? nil : job.first(100)
    end

    # The install's jobs from GitHub, added to the ones kept, or a note why they couldn't be read.
    def jobs(run, log, tenant, name, vm)
      target = RunnerTarget.parse(vm["target"])
      return { jobs_note: "Set up the GitHub integration to read the runners' jobs." } unless @app && target
      return { jobs_note: "No runner is registered, so there are no jobs." } if vm["runners"].none? { _1["registered"] }

      previous = RunnerRead.find_by(tenant:, name:)
      known = Array(previous&.scanned_runs)
      since = Time.current - RunnerRead::WINDOW
      found = read_jobs(run, log, target, RunnerTarget.names(name, MAX_RUNNERS), since, known)
      # A run read again (in progress, or attempted again) replaces its jobs. When GitHub listed every run of the week,
      # a run it no longer lists is past it; past the pages one read lists, older runs' jobs stay until the week ends.
      # Every repository's runs were listed only when no page limit and no repository limit stopped the listing.
      everything = found[:listed_all] && !found[:repositories_cut]
      run_id = ->(key) { key.to_s.split("/").first }
      read, seen = [ found[:read], found[:seen] ].map { _1.map(&run_id) }
      kept = Array(previous&.jobs).reject do |job|
        read.include?(run_id.(job["run"])) || (everything && seen.exclude?(run_id.(job["run"]))) ||
          (Time.zone.parse(job["started_at"].to_s) || Time.current) < since
      end
      jobs = (kept + found[:jobs]).uniq { _1["id"] }.sort_by { -(Time.zone.parse(_1["started_at"].to_s) || Time.current).to_f }.first(500)
      scanned = everything ? (known & found[:seen]) | found[:completed] : (known | found[:completed]).last(SCANNED_KEPT)
      { jobs:, scanned_runs: scanned, jobs_read_at: Time.current, jobs_note: partial_note(found) }
    rescue Runs::Failure => e
      log.console("GitHub's jobs couldn't be read: #{e.message}")
      { jobs_note: "GitHub's jobs couldn't be read: #{e.message}".first(300) }
    end

    # Each repository's runs, read with one narrowed token and one budget of job reads across them. An organization's
    # repository that can't be listed is noted, and the others still read; the one repository's failure is the read's.
    def read_jobs(run, log, target, names, since, known)
      repositories, token = @app.jobs_access(target)
      found = { jobs: [], seen: [], read: [], completed: [], listed_all: true, complete: true, errors: [], repositories_cut: repositories.size > MAX_REPOSITORIES }
      budget = MAX_READS
      repositories.first(MAX_REPOSITORIES).each do |repository|
        one = Integrations::Github.new(repository:, token:, beat: -> { run.beat! }).runner_jobs(runner: names, since:, known:, max_reads: budget)
        budget -= one[:read].size
        %i[jobs seen read completed errors].each { found[_1].concat(one[_1]) }
        found[:listed_all] &&= one[:listed_all]
        found[:complete] &&= one[:complete]
      rescue Runs::Failure => e
        raise unless target.org?

        found[:errors] << "#{repository}'s workflow runs: #{e.message}"
      end
      found[:errors].each { log.console("GitHub: #{_1}") }
      found
    end
  end
end
