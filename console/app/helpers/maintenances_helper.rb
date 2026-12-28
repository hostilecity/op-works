# Maintenance on an instance's page, its tunnel's Routes and Instances (INSTANCE-MAINTENANCE; mockups instance-maintenance*.html,
# screen principles): the button, the badge, one status line under the header, and what each dialog says. An instance that no
# tunnel of the console's routes to shows nothing of it.
module MaintenancesHelper
  def maintenance_board = @maintenance_board ||= MaintenanceBoard.new

  def instance_maintenance = maintenance_board.status(@instance.name)

  # The controller's, or, where another one shows the page again (AccessControlController), a new one.
  def maintenance_request = @maintenance ||= MaintenanceRequest.new(name: @instance.name, turn: params[:turn].to_s)

  # Why it can't be turned on or off, or nil, for the button.
  def maintenance_stop(turn) = MaintenanceRequest.new(name: @instance.name, turn:, board: maintenance_board).stop

  # What the header offers: "on", "off", or nil where the status line has the buttons, or while one goes on.
  def maintenance_offered
    case instance_maintenance.state
    when nil, :off then "on"
    when :on, :partly, :change_failed then "off"
    end
  end

  def maintenance_badge(status)
    if status.on? then tag.span("Maintenance", class: "attention-chip attention-warn")
    elsif status.unclear? then tag.span("Maintenance unknown", class: "attention-chip bg-canvas text-muted")
    end
  end

  # app: another instance's name, from the Routes of the tunnel on this one.
  def maintenance_dialog_path(instance, turn, tab: nil, app: nil) = instance_path(instance, tab:, dialog: "maintenance", turn:, app:)

  MAINTENANCE_LEVELS = { on: :warn, differ: :warn, off: :ok }.freeze

  # [ level, words ] of the status line once nothing goes on.
  def maintenance_line(status)
    [ MAINTENANCE_LEVELS.fetch(status.state, :fail), maintenance_words(status) ]
  end

  def maintenance_progress(status)
    tunnel, what = status.waits_for
    changing = status.state == :changing
    return "#{changing ? 'What visitors get changes' : "Maintenance turns #{status.turn}"} after #{tunnel}'s running #{what}" if tunnel

    doing = changing ? "change what visitors get" : "turn #{status.turn} maintenance"
    status.run.queued? ? "Waiting to #{doing}" : Wording.doing(doing.upcase_first)
  end

  # The turn that Retry asks for, or nil.
  def maintenance_retry(status) = { on_failed: "on", partly: "on", change_failed: "on", off_failed: "off" }[status.state]

  # Whether a route's instance shows the page on this tunnel, or may.
  def route_in_maintenance(tunnel_instance, vm)
    maintenance_board.status(vm).sides.find { _1.tunnel.instance == tunnel_instance && _1.actual != :off }
  end

  # What visitors to these instances get in maintenance, as a word: page, JSON, or both (MAINTENANCE-JSON).
  def maintenance_sent(*names) = names.map { maintenance_board.status(_1).json? ? "JSON" : "page" }.uniq.sort.reverse.join(" and ")

  # What a reboot takes from visitors with maintenance on (INSTANCE-REBOOT's dialog): the hostnames that keep the page, as
  # their tunnel is elsewhere; those of its own that lose it with its own tunnel; and the other instances whose page is there.
  RebootMaintenance = Data.define(:kept, :lost, :others)

  def reboot_maintenance(instance)
    there = maintenance_board.status(instance.name).sides.select { _1.actual == :on }
    lost, kept = there.partition { _1.tunnel.instance == instance }.map { |sides| sides.flat_map(&:hostnames).sort }
    own = maintenance_board.tunnels.find { _1.instance == instance }
    others = own ? (maintenance_board.names_on(own) - [ instance.name ]).select { own.hostnames(_1).any? } : []
    RebootMaintenance.new(kept:, lost:, others:)
  end

  # The hostnames of a retired instance's tunnels elsewhere that go on showing the page, and those tunnels' instances.
  def retire_maintenance(instance)
    sides = maintenance_board.status(instance.name).sides.select { _1.actual != :off && _1.tunnel.instance != instance && _1.hostnames.any? }
    [ sides.flat_map(&:hostnames).uniq.sort, sides.map { _1.tunnel.instance } ]
  end

  private

  def maintenance_words(status)
    case status.state
    when :on then maintenance_on_words(status)
    when :off then "Maintenance is off. Visitors get the app again."
    when :partly then partly_words(status)
    when :silent then "The maintenance #{status.answer ? 'JSON' : 'page'} isn't answering. Visitors get an error."
    when :other then "Visitors don't get what is set here for maintenance. Change it, or turn maintenance off."
    when :tunnel_down then "#{status.down.name}'s tunnel is down, and every site on it."
    when :differ then status.there? ? "The maintenance #{status.json? ? 'JSON' : 'page'} is up, but the console has maintenance off. Which is right?" : "Visitors get the app, but the console has maintenance on. Which is right?"
    when :unknown then "The console can't tell what visitors see now."
    else status.failing.words
    end
  end

  def maintenance_on_words(status)
    shown = status.hostnames.any? ? safe_join([ "Visitors to ", hostname_list(status.hostnames), status.answer ? " get JSON with code #{status.answer.code}." : " see the maintenance page." ]) : "Maintenance is on, but no tunnel sends a hostname here now."
    safe_join([ shown, (with_times(" On since %s, by %s.", local_time(status.since), status.by) if status.since) ].compact)
  end

  def partly_words(status)
    hostnames = status.left_out.flat_map(&:hostnames).uniq.sort
    why = " #{status.failing.tunnel} can't be reached." if status.failing&.outcome == "unreachable"
    safe_join([ hostname_list(hostnames), " still #{hostnames.one? ? 'shows' : 'show'} the app#{why ? ':' : '.'}", why ].compact)
  end
end
