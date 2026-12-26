# One stop or start of an instance (INSTANCE-POWER, FR-2.5), read from its run as a Reboot is: what the run saw
# (runs.power) decides how it ended.
#
# runs.power: asked_at (saved before the host is asked), outcome with why (nothing was asked for), and done_at. A Check
# again's run (look_only) starts with asked_at of the one it looks at.
#
# turn: "off" or "on". With a change_request it is the end of that change, which found the instance off and whose apply
# turned it on (Runs::ApplyJob#left_off): it is off again, as it was, and nobody pressed anything.
class Power < Reboot
  JOB = "power".freeze
  FACTS = "power".freeze

  DONE = "done".freeze
  NOT_STOPPED = "not_stopped".freeze
  STILL_ON = "still_on".freeze
  NOT_STARTED = "not_started".freeze
  NOT_UP = "not_up".freeze
  NOT_KNOWN = "power_not_known".freeze
  LEVELS = { DONE => :ok, NOT_STOPPED => :fail, STILL_ON => :warn, NOT_STARTED => :fail, NOT_UP => :fail, NOT_KNOWN => :fail }.freeze
  CARRIED = %w[asked_at].freeze

  # How long one that ends a change waits for what is running on the instance, a backup mostly, and how long after a start
  # a backup that was due while it was off may still begin: its timer is persistent, and starts it up to 5 minutes late
  # (ansible/roles/backup_agent).
  WAIT_FOR_WORK = 2.hours
  SETTLED = 6.minutes

  # Its change's own runs on the instance go first, which can take long.
  STANDS_FOR_CHANGE = 6.hours

  # Those still queued too long, as Reboot.expire!. One of a change counts from its own, longer time.
  def self.expirable(now) = super.select { new(_1).expired?(now:) }

  # Nothing once the instance has since been seen as it was asked to be, however it came to it.
  def self.shown(instance, **) = super&.then { |power| power unless [ NOT_STOPPED, STILL_ON, NOT_STARTED, NOT_KNOWN ].include?(power.outcome) && instance.power_state == power.turn }

  def turn = run.parameters["turn"]

  def on? = turn == "on"

  # Ends a change, and hasn't asked yet: it waits for what is running on the instance.
  def waits_for_work? = change? && under_way? && !asked?

  def change? = run.parameters.key?("change_request")

  def expired?(now: Time.current) = run.created_at < now - (change? ? STANDS_FOR_CHANGE : STANDS_FOR)

  def not_done = on? ? NOT_STARTED : NOT_STOPPED

  def unknown = NOT_KNOWN

  def ended_well?(now) = outcome == DONE && time("done_at") < now - SHOWN_FOR

  def level = LEVELS.fetch(outcome)

  def retry? = [ NOT_STOPPED, NOT_STARTED, STILL_ON ].include?(outcome)

  def check_again? = [ NOT_UP, NOT_KNOWN ].include?(outcome)

  # Asked for and never seen to happen: it may still.
  def unseen? = asked? && [ STILL_ON, NOT_KNOWN ].include?(outcome)

  def words(outcome = self.outcome)
    case outcome
    when DONE then on? ? "#{name} is running." : "#{name} is off."
    when NOT_STOPPED, NOT_STARTED then "#{name} was not #{on? ? 'started' : 'stopped'}#{": #{facts['why']}" if facts['why']}."
    when STILL_ON then "#{name} was asked to stop but is still running after #{WAIT.inspect}. It may yet stop. Its power is never cut from here."
    when NOT_UP then "#{name} is on, but isn't answering after #{WAIT.inspect}. Look at its console in ESXi."
    else "#{name} was asked to #{on? ? 'start' : 'stop'}, but the console can't tell whether it did."
    end
  end
end
