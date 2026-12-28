# The console's copy of an instance's maintenance (INSTANCE-MAINTENANCE, FR-6.8; ADR 0001's exception): on or off, since when
# and by whom, and the tunnels it is on. The truth is on each tunnel's instance (ansible/roles/cloudflare_tunnel,
# tunnel_state.py), which a services run never changes from here but for an instance's first route on that tunnel, or on an
# instance with no record of its own (playbook_vars). Where the two differ, the page says so and asks (MaintenanceStatus).
#
# on: from the press that turns it on, and until no tunnel has it any more. So a route that a services run applies while it
# is being turned on already goes to the page.
#
# answer: the JSON its visitors get in the page's place, { code, body }, or nil for the page (MaintenanceAnswer), as the last
# switch that worked left it. last_json: the last one asked for, for the dialog the next time.
class Maintenance < ApplicationRecord
  belongs_to :instance

  class << self
    # The names in maintenance, a retired instance's too, for as long as a route names it.
    def names = where(on: true).joins(:instance).distinct.order("instances.name").pluck("instances.name")

    # What every run of the tunnel's role is given (Runs::AnsibleWork#playbook).
    # routed: the names that tunnel routes to, the only ones whose JSON it needs.
    def playbook_vars(routed) = { "cloudflare_tunnel_maintenance" => names, "cloudflare_tunnel_maintenance_answers" => answers(routed), "cloudflare_tunnel_renamed" => renamed }

    # { name => its JSON, as a playbook is given it }, of those that send some.
    def answers(names)
      where(on: true).where.not(answer: nil).joins(:instance).includes(:instance).where(instances: { name: names }).order(:changed_at).to_h { [ _1.instance.name, _1.sends.to_playbook ] }
    end

    # Every rename of an instance, oldest first (INSTANCE-RENAME), for a tunnel's record, which has the names of when it was
    # last written, and the time of the last rename it has taken in. Dated, not a map from old to new: an old name may be
    # another instance's since.
    def renamed(names = InstanceNames.new) = names.renames.map { { "at" => _1.at.utc.iso8601(6), "from" => _1.from, "to" => _1.to } }

    # The names a tunnel's record has (found, as a read gave it), as the instances are called now.
    def current_names(found, names = InstanceNames.new) = Array(found["names"]).map(&since_read(found, names))

    # { name => what its visitors get there }: a digest (MaintenanceAnswer), nil for the page, or :other for something that the
    # record doesn't say, the same way.
    def current_answers(found, names = InstanceNames.new)
      wrong, answers = Array(found["wrong"]), found["answers"].to_h
      Array(found["names"]).to_h { |name| [ since_read(found, names).(name), wrong.include?(name) ? :other : answers[name] ] }
    end

    # The rename that is under way on the switch's instance, or on its tunnel or the tunnel's instance, or nil: its apply had its
    # turn (Runs::RootTurn), so the switch waits for it. The other way round, it waits for the switch (switches_of).
    def rename_in_way(switch)
      Run.where(job_type: "apply", state: "running").where.not(turn_roots: nil).filter_map(&:change_request).find { _1.kind == "rename" && _1.renames_with?(switch.run.root, switch.tunnel, switch.app) }
    end

    # The switches, queued or running, that a rename waits for.
    def switches_of(change)
      names = InstanceNames.new
      Run.where(job_type: "maintenance", state: %w[queued running]).order(:id).map { MaintenanceSwitch.new(_1, names) }.select { change.renames_with?(_1.run.root, _1.tunnel, _1.app) }
    end

    # The instance of a name: the one there now, else the last that was.
    def instance_of(name) = Instance.current.find_by(name:) || Instance.where(name:).order(:removed_at).last

    # One at a time for a name: a press, a run's end and a read each decide from what the others left.
    def deciding(name)
      transaction do
        connection.execute(sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "maintenance:#{name}" ]))
        yield
      end
    end

    # Its rows by a name: the current instance's, and a retired one's of the same name.
    def of(name) = where(instance_id: Instance.where(name:).select(:id))

    # Turned on, from the press. answer: what it is to send, which one that is on already does only once a tunnel has it.
    def wanted!(instance, answer = nil)
      row = create_or_find_by!(instance:)
      row.update!(on: true, answer: answer&.to_h, changed_by_label: nil, changed_at: nil) unless row.on?
      row
    end

    # The JSON to start from the next time.
    def remember!(instance, answer) = (create_or_find_by!(instance:).update!(last_json: answer.to_h) if answer)

    # A tunnel has it now, or hasn't. by: who asked. answer: what it sends.
    def switched!(name, tunnel, turn, by:, answer: nil, at: Time.current)
      return on!(name, tunnel, by:, answer:, at:) if turn == "on"

      of(name).where(on: true).find_each do |row|
        left = row.tunnels - [ tunnel.id ]
        left.any? ? row.update!(tunnels: left) : row.update!(tunnels: [], on: false, answer: nil, changed_by_label: by, changed_at: at)
      end
    end

    # It didn't come on there: off again when no tunnel has it, or may still.
    def not_on!(name)
      return if may_come_on?(name)

      of(name).where(on: true, tunnels: []).update_all(on: false, answer: nil, changed_by_label: nil, changed_at: nil, updated_at: Time.current)
    end

    # A tunnel is gone with its instance's services, or the instance: it is on no longer there, nor may a switch there that
    # ended without knowing have turned it on. Neither its switches nor its last read say anything of a tunnel installed there
    # later.
    def tunnel_gone!(tunnel, actor: Audit::SYSTEM)
      board = MaintenanceBoard.new
      asked = board.switches_on(tunnel).map(&:app)
      Run.where(id: board.runs_on(tunnel), state: Run::FINISHED).update_all("maintenance = coalesce(maintenance, '{}') || '{\"gone\": true}'")
      TunnelRead.for(tunnel)&.then { _1.update!(vm: _1.vm.except("maintenance")) }
      where(on: true).includes(:instance).select { _1.tunnels.include?(tunnel.id) || (_1.tunnels.empty? && asked.include?(_1.instance.name)) }
                     .each { |found| deciding(found.instance.name) { gone_from!(found.reload, tunnel, actor) } }
    end

    # A new instance has the name of one that was in maintenance: it never starts in it unseen. A page a tunnel still
    # shows for the name is turned off, on every tunnel. Returns the runs. Nor has it the earlier one's last JSON.
    def end_for_new!(name, actor: Audit::SYSTEM)
      deciding(name) do
        of(name).update_all(last_json: nil)
        status = MaintenanceBoard.new.status(name)
        next [] unless of(name).exists?(on: true) || status.sides.any? { _1.actual != :off }

        Audit.record(actor:, action: Audit::Actions::MAINTENANCE_ENDED, target: instance_of(name), target_label: (name unless instance_of(name)), changes: { "why" => "a new instance has the name #{name}" })
        MaintenanceRequest.start!(name, "off", status.sides, actor:)
      end
    end

    # What a tunnel_read found on a tunnel: the runs that ended without knowing are settled by it, and a tunnel that got an
    # instance's first route while it is on is one of its own now. Nothing else is changed by a read.
    def read!(tunnel, found, at: Time.current)
      return unless MaintenanceStatus.certain?(found)

      there = current_answers(found)
      MaintenanceBoard.new.switches_on(tunnel).select(&:unknown?).each { |switch| settle!(switch, tunnel, there, at) }
      there.each_key do |name|
        deciding(name) do
          row = of(name).find_by(on: true)
          row.update!(tunnels: row.tunnels | [ tunnel.id ]) if row && row.tunnels.exclude?(tunnel.id) && first_route?(row)
        end
      end
    end

    private

    # What a name in a tunnel's record is called now.
    def since_read(found, names)
      since = renamed(names).select { _1["at"] > found["renamed"].to_s }
      ->(name) { since.reduce(name) { |now, rename| rename["from"] == now ? rename["to"] : now } }
    end

    # A switch that turns it on goes on, or the last one on a tunnel ended without knowing whether it did.
    def may_come_on?(name)
      board = MaintenanceBoard.new
      return true if board.turning_on?(name)

      board.tunnels.filter_map { board.switch(name, _1) }.any? { _1.turn == "on" && [ MaintenanceSwitch::UNKNOWN, MaintenanceSwitch::TUNNEL_DOWN ].include?(_1.outcome) }
    end

    def gone_from!(row, tunnel, actor)
      left = row.tunnels - [ tunnel.id ]
      return if left.empty? && may_come_on?(row.instance.name)

      row.update!(tunnels: left, on: left.any?, **({ answer: nil, changed_by_label: nil, changed_at: nil } if left.empty?).to_h)
      Audit.record(actor:, action: Audit::Actions::MAINTENANCE_ENDED, target: row.instance, changes: { "tunnel" => tunnel.name, "why" => "the tunnel was removed" })
    end

    def on!(name, tunnel, by:, answer:, at:)
      instance = instance_of(name) or return # none the console ever knew: the tunnel's record alone says so
      row = wanted!(instance, answer)
      first = row.tunnels.empty?
      row.update!(tunnels: row.tunnels | [ tunnel.id ], answer: answer&.to_h, **({ changed_by_label: by, changed_at: at } if first).to_h)
    end

    # It is on elsewhere already, so this tunnel's is no difference to ask about.
    def first_route?(row) = row.tunnels.any?

    # there: what the tunnel has of each name. One that changes what is sent worked only if that is what it sends now.
    def settle!(switch, tunnel, there, at)
      switch.deciding do
        on = there.key?(switch.app)
        turn = on ? "on" : "off"
        next switch.note!(settled: "kept") if on && switch.change? && there[switch.app] != switch.answer&.digest

        switch.note!(settled: turn)
        next not_on!(switch.app) if switch.turn == "on" && !on
        next if switch.turn == "off" && on

        switched!(switch.app, tunnel, turn, by: switch.run.started_by_label, answer: switch.answer, at:)
        switch.audit!
      end
    end
  end

  # What its visitors get in the page's place, or nil; and the last JSON asked for, or nil.
  def sends = MaintenanceAnswer.load(answer)

  def last_sent = MaintenanceAnswer.load(last_json)
end
