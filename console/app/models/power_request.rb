# Stop or start an instance from its page (INSTANCE-POWER, FR-2.5, ADR 0001's exception; mockups power-*.html). What stops
# it is a reboot's (RebootRequest), checked for the button, when the form is posted, and by the worker before it asks
# (Runs::PowerJob). A protected instance can be stopped; the console's own can't.
class PowerRequest < RebootRequest
  ACTIONS = { "off" => Audit::Actions::INSTANCE_STOP_REQUESTED, "on" => Audit::Actions::INSTANCE_START_REQUESTED }.freeze

  attr_reader :turn

  # turn: "off" or "on".
  def initialize(turn:, **)
    @turn = turn
    super(**)
  end

  # Whether a stop's runner takes GitHub jobs, which wait for it until it is started.
  def runner? = InstanceService.for(instance)&.services.to_h.key?("github_runner")

  private

  def verb = turn == "on" ? "Start" : "Stop"

  def history = Power

  # A press says what the instance should be from now on, so a stop still owed to a change isn't any more.
  def start_run(actor, **extra)
    Runs.start_once!("power", tenant: instance.tenant, name: instance.name, actor:, turn:, **extra).tap { |run| instance.update_columns(stop_owed_for: nil) if run && !extra[:look_only] }
  end

  def requested = ACTIONS.fetch(turn)

  def stopped_by_power
    name = instance.name
    return Stop.new(message: "#{name} is suspended.", short: "Suspended: can't #{verb.downcase}", why: "it is suspended") if instance.power_state == "suspended"
    return unless instance.power_state == turn

    Stop.new(message: "#{name} is #{turn == 'on' ? 'running' : 'off'} already.", short: turn == "on" ? "Running already" : "Off already", why: "it is #{turn} already")
  end
end
