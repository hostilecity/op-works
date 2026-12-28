# Stop and Start on an instance's page and in the lists' menus (INSTANCE-POWER; mockups power-*.html), as Reboot is
# (RebootsHelper): the button or the short reason in its place, and one status line, which a reboot since takes over.
module PowersHelper
  # What the page says of the instance's latest stop or start, or nil.
  def instance_power = defined?(@instance_power) ? @instance_power : (@instance_power = Power.shown(@instance))

  def instance_powering? = instance_power&.under_way? && !instance_power.look_only? || false

  # The request for the other state than it has, with why it can't be done now.
  def power_request(turn) = (@power_requests ||= {})[turn] ||= PowerRequest.new(instance: @instance, turn:)

  # Whether the header has Start, in Reboot's place, or why it can't: only of one that is off, and not where the line has it.
  def start_in_header? = @instance.power_state == "off" && !instance_powering? && (!instance_power&.retry? || power_request("on").stop.present?)

  # Whether a menu has Stop, or Start. One that can't be done now is left out, as Reboot is. board: read once for every row.
  def power_offered?(instance, turn, board: reboot_board) = PowerRequest.new(instance:, turn:, board:).stop.nil?

  def stop_dialog_path(instance, tab: nil) = instance_path(instance, tab:, dialog: "stop")

  # Start's button: it asks for a code where one is due, and for nothing else.
  def start_button(instance, tab: nil, **, &)
    button_to(start_instance_path(instance), params: { tab: }.compact, form: { data: { turbo: false, second_factor: true } }, **, &)
  end

  # What the page says while a change that found the instance off has it on, or nil.
  def power_owed_words(instance)
    change = instance.stop_owed_for && !instance_powering? && instance.running? && ChangeRequest.find_by(id: instance.stop_owed_for) or return
    return "#{instance.name} was off before it was rebuilt. It stays on until its services are installed, then it is stopped again." if change.kind == "rebuild"

    safe_join([ "#{instance.name} was off before ", link_to("change ##{change.id}", change_request_path(change)), ". It is stopped again once that is done." ])
  end

  # The status line's words while it goes on.
  def power_progress(power)
    return "Checking whether #{power.name} is #{power.on? ? 'running' : 'off'}" if power.look_only?
    return "#{power.on? ? 'Start' : 'Stop'} waits for what is running on it" if power.waits_for_work? || (power.run.queued? && reboot_board.read_before(power.run))

    return "Waiting to #{power.on? ? 'start' : 'stop'}" if power.run.queued?

    power.on? ? "Starting" : "Stopping"
  end
end
