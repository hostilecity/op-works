# What the latest runner_read found on one VM with the GitHub runner (SERVICE-TABS-RUNNER, FR-4.2): one row per VM,
# replaced by each read. Status and the current job come from the VM (vm); the last jobs from GitHub's jobs API (jobs),
# kept for a week, with the workflow runs already read (scanned_runs) so a read asks GitHub only about new ones.
#
# online: the service is active and no job runs. busy: a job runs. offline: the service isn't active, or the runner
# isn't installed or registered. unreachable: the read couldn't reach the VM. failed: the read failed otherwise. The
# last two keep what the read before them found (vm, jobs), which the tab shows as older.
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

  # The job running now, from the VM (its name and how long it has run), with what GitHub says of it when GitHub lists
  # it as in progress on this runner: workflow, run, ref and link. nil unless busy.
  def current_job
    return nil unless busy?

    github = jobs.find { _1["status"] == "in_progress" && (vm["job"].nil? || _1["name"] == vm["job"]) }
    { "name" => vm["job"] || github&.dig("name"), "seconds" => vm["worker_seconds"], "github" => github }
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
