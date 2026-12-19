# What the latest runner_read found on one VM with the GitHub runner (SERVICE-TABS-RUNNER, RUNNER-REGISTRATION-SCOPE,
# FR-4.2): one row per VM, replaced by each read. Each runner's status and current job come from the VM (vm, its
# runners); the last jobs of every runner from GitHub's jobs API (jobs, each with its repository and runner), kept for a
# week, with the workflow runs already read (scanned_runs) so a read asks GitHub only about new ones.
#
# A runner is online when its service is active and registered and no job runs, busy while a job runs, and offline
# otherwise. The read's state: busy while any runner is busy, online while any is online, offline otherwise (no runner,
# or none active); unreachable when the read couldn't reach the VM, failed when it failed otherwise. The last two keep
# what the read before them found (vm, jobs), which the tab shows as older.
class RunnerRead < ApplicationRecord
  STATES = %w[online busy offline unreachable failed].freeze
  # The jobs kept, and counted on the tab.
  WINDOW = 7.days
  # How often the worker reads each runner (config/recurring.yml); a read older than STALE_AFTER is shown as such.
  EVERY = 5.minutes
  STALE_AFTER = 15.minutes
  # GitHub's labels every self-hosted Linux x64 runner has, before the ones it was registered with.
  DEFAULT_LABELS = %w[self-hosted Linux X64].freeze

  belongs_to :run, optional: true

  validates :state, inclusion: { in: STATES }
  validates :tenant, :name, presence: true

  def self.for(instance) = find_by(tenant: instance.tenant, name: instance.name)

  # A runner's status from the VM: online, busy or offline.
  def self.status_of(runner)
    return "offline" unless runner["service"] && runner["registered"] && runner["active_state"] == "active"

    runner["worker_seconds"] ? "busy" : "online"
  end

  # The read's state from the VM's runners.
  def self.state_of(vm)
    statuses = Array(vm["runners"]).map { status_of(_1) }
    %w[busy online].find { statuses.include?(_1) } || "offline"
  end

  # Saves a read of the VM over the one before it. vm: nil keeps the previous read's (an unreachable or failed read).
  def self.record!(tenant:, name:, run:, state:, vm: nil, github: nil, now: Time.current)
    transaction do
      row = lock.find_or_initialize_by(tenant:, name:)
      row.assign_attributes(run:, state:, read_at: now)
      row.vm = vm if vm
      row.assign_attributes(github) if github
      row.save!
      row
    end
  end

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }

  def stale?(now: Time.current) = read_at < now - STALE_AFTER

  def labels = DEFAULT_LABELS + Array(vm["labels"])

  # The install's one target, as main's services file had it at the read.
  def target = RunnerTarget.parse(vm["target"])

  # Each runner from the VM with its status and, while busy, its job: its name and how long it has run, with what GitHub
  # says of it when GitHub lists it as in progress on that runner (workflow, repository, link).
  def runners
    Array(vm["runners"]).map do |runner|
      status = self.class.status_of(runner)
      github = jobs.find { _1["status"] == "in_progress" && _1["runner"] == runner["name"] && (runner["job"].nil? || _1["name"] == runner["job"]) } if status == "busy"
      runner.merge("status" => status, "github" => github)
    end
  end

  # The kept jobs started within the window before now, newest first.
  def recent_jobs(now: Time.current)
    jobs.select { (time = job_time(_1)) && time >= now - WINDOW }.sort_by { -job_time(_1).to_f }
  end

  # { total:, failed:, cancelled: } of the finished jobs in the window.
  def tally(now: Time.current)
    finished = recent_jobs(now:).select { _1["status"] == "completed" }
    { total: finished.size, failed: finished.count { _1["conclusion"] == "failure" }, cancelled: finished.count { _1["conclusion"] == "cancelled" } }
  end

  def job_time(job) = Time.zone.parse(job["started_at"].to_s)
end
