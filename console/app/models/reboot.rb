# One reboot of an instance (INSTANCE-REBOOT, FR-2.5), read from its run: what the run saw (runs.reboot) decides how it
# ended, so a run cut off at any point is never taken for more or less than it was.
#
# runs.reboot: asked_at (saved before the restart is asked for) and boot_id (the server's before it), stopped_at (its
# tools were first seen to stop), outcome with why (a reboot not asked for), back_at and away_seconds, and checked (its
# services check was seen to). restarted: its new boot was seen. A Check again's run (look_only) starts with asked_at,
# boot_id, stopped_at and restarted of the reboot it looks at (CARRIED).
class Reboot
  # How one ends, each but back also its run's failure reason (Run::FAILURE_REASONS).
  BACK = "back".freeze
  NOT_REBOOTED = "not_rebooted".freeze
  STILL_RUNNING = "still_running".freeze
  NO_SIGN_IN = "no_sign_in".freeze
  NOT_KNOWN = "not_known".freeze
  NOT_BACK = "not_back".freeze
  LOST = "lost".freeze
  LEVELS = { BACK => :ok, NOT_REBOOTED => :fail, STILL_RUNNING => :fail, NO_SIGN_IN => :warn, NOT_KNOWN => :warn, NOT_BACK => :fail, LOST => :fail }.freeze

  # How long the worker waits for the instance, and how long the page says it is back.
  WAIT = 10.minutes
  # How long a press stands before its run asks: later, it would restart the instance when nobody expects it any more, and
  # every apply on its root would have waited.
  STANDS_FOR = 15.minutes
  TOO_LATE = "it waited too long".freeze
  SHOWN_FOR = 10.minutes

  CARRIED = %w[asked_at boot_id stopped_at restarted].freeze

  # Its job type, and the column its run keeps what it saw in. Power has its own.
  JOB = "reboot".freeze
  FACTS = "reboot".freeze
  # What turns an instance's guest off or on: each keeps an apply on its root waiting, and is the page's one status line.
  JOBS = %w[reboot power].freeze

  attr_reader :run

  def initialize(run) = @run = run

  # Ends those still queued past STANDS_FOR (Runs.recover_interrupted!), so the applies on their roots go on. Returns how
  # many. A Check again that never ran leaves what it looks at unknown, as before it.
  def self.expire!(now: Time.current)
    expirable(now).count do |waiting|
      Run.transaction do
        run = Run.lock.find(waiting.id)
        next false unless run.queued?

        new(run).expired!(now:)
      end
    end
  end

  def self.expirable(now) = Run.where(job_type: self::JOB, state: "queued", created_at: ...(now - STANDS_FOR)).order(:id).to_a

  # The reboots, stops and starts queued or running on these roots (keys), oldest first; not Check again, which changes nothing.
  def self.on(roots) = Run.where(job_type: JOBS, state: %w[queued running], root: roots).where.not("parameters ? 'look_only'").order(:id)

  # What one is called: "reboot", "stop" or "start".
  def self.noun(run) = run.job_type == "power" ? { "on" => "start", "off" => "stop" }.fetch(run.parameters["turn"]) : "reboot"

  # The instance's runs since it was last made: never an earlier one's of the same name, or from before its rebuild,
  # or of the one that had its name before a rename gave it (INSTANCE-RENAME).
  def self.runs_of(instance)
    runs = Run.where(job_type: JOBS, root: instance.tenant).where("parameters->>'instance' = ?", instance.name).order(:id)
    made = instance.instance_file && ChangeRequest.where(kind: %w[request rebuild rename], target_path: instance.instance_file).maximum(:merged_at)
    made ? runs.where(created_at: made..) : runs
  end

  # What the instance's page says: its latest, until 10 minutes after it was back, unless it was stopped or started since. Or nil.
  def self.shown(instance, now: Time.current)
    last = runs_of(instance).last
    return nil unless last&.job_type == self::JOB

    found = new(last)
    found unless found.ended_well?(now)
  end

  # The latest that asked for a restart, which Check again looks at. Or nil.
  def self.asked(instance) = runs_of(instance).where(job_type: self::JOB).where("#{self::FACTS} ->> 'asked_at' IS NOT NULL").last&.then { new(_1) }

  def facts = run[self.class::FACTS].to_h

  def note!(**facts) = run.update_columns(self.class::FACTS => self.facts.merge(facts.stringify_keys).compact)

  def expired?(now: Time.current) = run.created_at < now - STANDS_FOR

  def expired!(now:)
    note!(outcome: not_done, why: TOO_LATE) unless look_only?
    run.update_columns(summary: words(facts["outcome"]))
    RunLog.new(run).console("Not started: it waited too long. Nothing was asked for.")
    run.finish!("failed", reason: facts["outcome"] || unknown, actor: Audit::SYSTEM, now:, from: "queued")
  end

  def time(name) = facts[name]&.then { Time.iso8601(_1) }

  def asked? = facts["asked_at"].present?

  def look_only? = run.parameters["look_only"].present?

  def name = run.parameters["instance"]

  def under_way? = !run.finished?

  # How it ended, or nil while it goes on. A run that ended without saying (its worker stopped) was not rebooted when
  # nothing had been asked, and otherwise isn't known.
  def outcome
    return nil if under_way?

    facts["outcome"] || (asked? ? unknown : not_done)
  end

  # How one ends that asked for nothing, and one that asked and never saw what came of it.
  def not_done = NOT_REBOOTED

  def unknown = LOST

  def ended_well?(now) = outcome == BACK && time("back_at") < now - SHOWN_FOR

  def level = LEVELS.fetch(outcome)

  # Reboot again, where the button is in its status line.
  def retry? = [ NOT_REBOOTED, STILL_RUNNING ].include?(outcome)

  # Look once more, restarting nothing.
  def check_again? = [ NO_SIGN_IN, NOT_BACK, LOST ].include?(outcome)

  # Whether the instance is known to run, so the header offers Reboot beside this one's line.
  def running? = [ BACK, NO_SIGN_IN, NOT_KNOWN ].include?(outcome)

  # A restart was asked for and never seen: it may still come.
  def unseen? = asked? && [ STILL_RUNNING, NOT_KNOWN, LOST ].include?(outcome)

  # It is back, but its run stopped before it had seen to the services check.
  def unchecked? = outcome == BACK && !facts["checked"]

  # One sentence, as the page, the run and its log say it.
  def words(outcome = self.outcome)
    case outcome
    when BACK then "#{name} is back.#{" It was away for #{away}." if away}"
    when NOT_REBOOTED then "#{name} was not rebooted#{": #{facts['why']}" if facts['why']}."
    when STILL_RUNNING then "#{name} was asked to reboot but is still running. It may yet restart."
    when NO_SIGN_IN then "#{name} restarted, but the console can't sign in to it."
    when NOT_KNOWN then "#{name} is running. The console can't tell whether it restarted."
    when NOT_BACK then "#{name} isn't back after #{WAIT.inspect}. Look at its console in ESXi."
    else "#{name} was asked to reboot, but the console can't tell whether it's back."
    end
  end

  # "48 seconds", or nil when either end of it wasn't seen.
  def away = facts["away_seconds"]&.then { ActiveSupport::Duration.build(_1).inspect }
end
