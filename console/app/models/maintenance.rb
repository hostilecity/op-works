# The console's copy of an instance's maintenance (INSTANCE-MAINTENANCE, FR-6.8; ADR 0001's exception): on or off, since when
# and by whom, and the tunnels it is on. The truth is on each tunnel's instance (ansible/roles/cloudflare_tunnel,
# tunnel_state.py), which a services run never changes from here but for an instance's first route on that tunnel, or on an
# instance with no record of its own (playbook_vars). Where the two differ, the page says so and asks (MaintenanceStatus).
#
# on: from the press that turns it on, and until no tunnel has it any more. So a route that a services run applies while it
# is being turned on already goes to the page.
class Maintenance < ApplicationRecord
  belongs_to :instance

  class << self
    # The names in maintenance, a retired instance's too, for as long as a route names it.
    def names = where(on: true).joins(:instance).distinct.order("instances.name").pluck("instances.name")

    # What every run of the tunnel's role is given (Runs::AnsibleWork#playbook).
    def playbook_vars = { "cloudflare_tunnel_maintenance" => names, "cloudflare_tunnel_renamed" => renamed }

    # The names a tunnel's record may still have for instances renamed since: { old => new }.
    def renamed = {}

    # The names a tunnel's record has, as the instances are called now.
    def current_names(names) = renamed.then { |map| Array(names).map { map.fetch(_1, _1) } }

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

    # Turned on, from the press.
    def wanted!(instance)
      row = create_or_find_by!(instance:)
      row.update!(on: true, changed_by_label: nil, changed_at: nil) unless row.on?
      row
    end

    # A tunnel has it now, or hasn't. by: who asked.
    def switched!(name, tunnel, turn, by:, at: Time.current)
      return on!(name, tunnel, by:, at:) if turn == "on"

      of(name).where(on: true).find_each do |row|
        left = row.tunnels - [ tunnel.id ]
        left.any? ? row.update!(tunnels: left) : row.update!(tunnels: [], on: false, changed_by_label: by, changed_at: at)
      end
    end

    # It didn't come on there: off again when no tunnel has it, or may still.
    def not_on!(name)
      return if may_come_on?(name)

      of(name).where(on: true, tunnels: []).update_all(on: false, changed_by_label: nil, changed_at: nil, updated_at: Time.current)
    end

    # A tunnel is gone with its instance's services, or the instance: it is on no longer there, nor may a switch there that
    # ended without knowing have turned it on. Neither its switches nor its last read say anything of a tunnel installed there
    # later.
    def tunnel_gone!(tunnel, actor: Audit::SYSTEM)
      switches = Run.where(job_type: "maintenance", root: tunnel.tenant, state: Run::FINISHED).where("parameters->>'instance' = ?", tunnel.name)
      asked = switches.where("NOT coalesce(maintenance, '{}') ? 'gone'").distinct.pluck(Arel.sql("parameters->>'app'"))
      switches.update_all("maintenance = coalesce(maintenance, '{}') || '{\"gone\": true}'")
      TunnelRead.for(tunnel)&.then { _1.update!(vm: _1.vm.except("maintenance")) }
      where(on: true).includes(:instance).select { _1.tunnels.include?(tunnel.id) || (_1.tunnels.empty? && asked.include?(_1.instance.name)) }
                     .each { |found| deciding(found.instance.name) { gone_from!(found.reload, tunnel, actor) } }
    end

    # A new instance has the name of one that was in maintenance: it never starts in it unseen. A page a tunnel still
    # shows for the name is turned off, on every tunnel. Returns the runs.
    def end_for_new!(name, actor: Audit::SYSTEM)
      deciding(name) do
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

      there = current_names(found["names"])
      unsettled(tunnel).each { |run| settle!(run, tunnel, there.include?(run.parameters["app"]), at) }
      there.each do |name|
        deciding(name) do
          row = of(name).find_by(on: true)
          row.update!(tunnels: row.tunnels | [ tunnel.id ]) if row && row.tunnels.exclude?(tunnel.id) && first_route?(row)
        end
      end
    end

    private

    # A switch that turns it on goes on, or the last one on a tunnel ended without knowing whether it did.
    def may_come_on?(name)
      return true if Run.where(job_type: "maintenance", state: %w[queued running]).exists?([ "parameters->>'app' = ? AND parameters->>'turn' = 'on'", name ])

      board = MaintenanceBoard.new
      board.tunnels.filter_map { board.switch(name, _1) }.any? { _1.turn == "on" && [ MaintenanceSwitch::UNKNOWN, MaintenanceSwitch::TUNNEL_DOWN ].include?(_1.outcome) }
    end

    def gone_from!(row, tunnel, actor)
      left = row.tunnels - [ tunnel.id ]
      return if left.empty? && may_come_on?(row.instance.name)

      row.update!(tunnels: left, on: left.any?, **({ changed_by_label: nil, changed_at: nil } if left.empty?).to_h)
      Audit.record(actor:, action: Audit::Actions::MAINTENANCE_ENDED, target: row.instance, changes: { "tunnel" => tunnel.name, "why" => "the tunnel was removed" })
    end

    def on!(name, tunnel, by:, at:)
      instance = instance_of(name) or return # none the console ever knew: the tunnel's record alone says so
      row = wanted!(instance)
      first = row.tunnels.empty?
      row.update!(tunnels: row.tunnels | [ tunnel.id ], **({ changed_by_label: by, changed_at: at } if first).to_h)
    end

    # It is on elsewhere already, so this tunnel's is no difference to ask about.
    def first_route?(row) = row.tunnels.any?

    # The latest run of each app on the tunnel, when it ended without saying what is so.
    def unsettled(tunnel)
      Run.where(job_type: "maintenance", root: tunnel.tenant).where("parameters->>'instance' = ?", tunnel.name).order(:id).group_by { _1.parameters["app"] }
         .filter_map { |_, runs| runs.last if runs.last.finished? && MaintenanceSwitch.new(runs.last).unknown? }
    end

    def settle!(run, tunnel, on, at)
      switch = MaintenanceSwitch.new(run)
      switch.deciding do
        turn = on ? "on" : "off"
        switch.note!(settled: turn)
        next not_on!(switch.app) if switch.turn == "on" && !on
        next if switch.turn == "off" && on

        switched!(switch.app, tunnel, turn, by: run.started_by_label, at:)
        switch.audit!
      end
    end
  end
end
