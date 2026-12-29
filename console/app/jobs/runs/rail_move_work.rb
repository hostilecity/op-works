module Runs
  # An instance's move between its tenant's rails (RAILS-MOVE, ADR 0026 section 9), inside the apply job: one approval, two roots, held
  # from the merge until it is done. Each step is recorded once done (MoveChange#move_step), and Resume goes on from the first that isn't.
  #
  # 1. closed: the network project without what no longer holds, and with nothing new. Main has all of it already, so the rules'
  #    files are written here as they are in between (RailMoveChange, between), for this one plan.
  # 2. carded: the tenant's root, which moves its network card in place.
  # 3. restarted, addressed, dns: as a move across tenants (MoveWork#guest).
  # 4. the network project as main has it, with what is new. OPNsense knows the instance by its name, so what lets others in to it waits
  #    until no old address can be left for it (RailMoveRequest::SETTLES): it would let them in to that.
  # Then, in one transaction, the console's record of it, the holds, and until when the rail it left takes nothing new.
  #
  # Every step's plan is made again just before it and may do only what the approval lists (RailMoveCheck).
  module RailMoveWork
    extend ActiveSupport::Concern

    RAIL_ORDER = { 1 => :close_rules, 2 => :move_card, 3 => :guest, 4 => :open_rules }.freeze

    private

    def execute_rail_move(change, run, log)
      resume = run.parameters["resume"].present?
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        steps.start(:final_checks)
        rail_move_blocked!(change)
        await_checks!(change, run, log)
        rail_move_blocked!(change)
        aliases_there!(change, log)
        merged_now = merge_move!(change, log) unless change.merged?
        in_workspace(run) do |workspace|
          main = clone(log, workspace, depth: resume ? nil : self.class::HISTORY)
          run.update_columns(commit_sha: main)
          resume ? resumed(change, workspace, log) : approved_plans(change, run, log, workspace, main, merged_now)
          back_to_dns(change, log) if resume && change.move_step == "dns"
          (change.move_step_number..4).each { send(RAIL_ORDER.fetch(_1), change, log, resume) }
          rail_moved!(change, log)
          steps.done
        end
      end
    ensure
      rail_moved_on(change, run, log)
    end

    # Its refusals once more, before anything is merged.
    def rail_move_blocked!(change)
      why = change.rail_move_refusal or return
      refuse_unmerged!(change, "#{why.delete_suffix('.')}: nothing was merged")
    end

    # What its services need outside is by OPNsense's aliases: one that is gone would stop this halfway.
    def aliases_there!(change, log)
      refuse_lost_aliases!(change, log, nothing: "nothing was merged") unless change.merged?
    rescue Runs::Failure => e
      raise if e.reason == "interrupted"

      refuse_unmerged!(change, e.message)
    end

    def close_rules(change, log, _resume)
      steps.start(:close_rules)
      if change.closing_rules.any?
        root = root_dir(@root_workspaces.fetch(Tenants::Roots::NETWORK), Tenants::Roots::NETWORK)
        as_main = change.rail_move["between"].to_h { |tenant, state| [ tenant, between_file(root, tenant, state) ] }
        begin
          rail_step(change, Tenants::Roots::NETWORK, log, :close)
        ensure
          as_main.each_value { |path, content| content ? path.write(content) : FileUtils.rm_f(path) }
        end
        log.console("Closed what no longer holds for #{change.instance_name}. Nothing new is open yet.")
      else
        steps.done(note: :no_rules)
      end
      change.move_step!("closed")
    end

    # Writes a tenant's rules as they are in between. Returns its path, and what main has there.
    def between_file(root, tenant, state)
      path = root.join(File.basename(Generated::TenantAccessFile.path_for(tenant)))
      had = (path.read if path.file?)
      state ? path.write(Generated::TenantAccessFile.new(tenant:, state:).content) : FileUtils.rm_f(path)
      [ path, had ]
    end

    def move_card(change, log, _resume)
      steps.start(:move_card)
      rail_step(change, change.root, log, :card)
      change.move_step!("carded")
      log.console("#{change.instance_name}'s network card is on #{change.target_rail.interface_name}.")
    end

    # Resumed at the last step: the address it had then may be another's by now, and its own another. Then its record comes first again,
    # and the time that OPNsense takes to follow it.
    def back_to_dns(change, log)
      name, rail = change.instance_name, change.target_rail
      address = rail && moved_address(guest_reader, name, rail)
      raise Runs::Failure.new("error", "#{name} has no address on its new rail now: nothing more was changed; resume once it has") unless address
      return if address == change.rail_move["new_address"]

      note_new_address!(change, name, address)
      change.note_rail_move!(dns_at: nil)
      change.move_step!("addressed")
      log.console("#{name} has #{address} now: its DNS record is updated again first.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the worker couldn't read #{name} over the vSphere API (#{log.mask(e.message)}): resume once it can")
    end

    def open_rules(change, log, _resume)
      steps.start(:open_rules)
      return steps.done(note: :no_rules) if change.opening_rules.empty?

      wait_to_settle(change, log) if change.opens_to_it?
      rail_step(change, Tenants::Roots::NETWORK, log, :open)
      log.console("Opened #{change.opening_rules.size} #{'rule'.pluralize(change.opening_rules.size)} for #{change.instance_name} on its new rail.")
    end

    def wait_to_settle(change, log)
      moved = Time.zone.parse(change.rail_move["dns_at"].to_s) || Time.current
      left = (moved + RailMoveRequest::SETTLES - Time.current).ceil
      return unless left.positive?

      log.console("Waiting #{(left / 60.0).ceil} minutes for OPNsense to follow #{change.instance_name} to its new address, before anything new is let in to it.")
      deadline = monotonic + left
      while monotonic < deadline
        @run.beat! || raise(Runs::Ended)
        pause([ MoveWork::MOVE_POLL, deadline - monotonic ].min)
      end
    end

    # A root's plan as it is now, checked for the step, then applied, under both roots' locks.
    def rail_step(change, key, log, step)
      dir = @root_workspaces.fetch(key)
      root = root_dir(dir, key)
      move_locks(change, change.roots) do
        plan = terraform_plan(log, dir, root, lock: true, record_settings: false)
        refuse_disk_changes!(plan)
        Runs::RailMoveCheck.new(change, step:).check!(key => plan)
        unasked_power_off(change, plan)&.then { raise Runs::Failure.new("refused", "#{_1}: nothing more was changed") }
        log.console("#{Tenants::Roots.label(key)}: #{plan.summary}")
        terraform_apply(log, dir, root)
      end
    end

    def rail_moved!(change, log)
      from, to = %w[from to].map { change.target_tenant.rail_for(change.rail_move[_1]) }
      free = Time.current + RailMoveRequest::SETTLES
      ChangeRequest.transaction do
        instance = Instance.current.find_by(tenant: change.root, name: change.instance_name)
        instance&.update!(rail: (to.posture if to.long_key?), ipv4: change.rail_move["new_address"] || instance.ipv4)
        TenantRail.where(id: from&.id).update_all(held_until: free, updated_at: Time.current)
        RootHold.release!(change)
        change.update!(state: "applied", move_step: "done")
      end
      log.console("#{change.instance_name} is on #{change.target_tenant.name}'s #{to.posture} rail. The #{from&.posture} rail takes nothing new until #{free.utc.strftime('%H:%M')} UTC.")
      log.console("Update anything that still holds #{change.rail_move["address"].presence || "its old address"}: #{MoveRequest::HOLDERS.to_sentence}.")
    end

    def rail_moved_on(change, run, log)
      next_step(log, "Couldn't start a plan to refresh the instances (%s); Refresh on Instances starts one.") { Runs.refresh_plans!(roots: [ change.root ], actor: Audit::SYSTEM) if change.reload.merged? }
      next_step(log, "Couldn't start the restart of #{change.instance_name}'s services (%s): start it from its Services tab.") { restart_services(change, run, log) } if change.applied?
    end
  end
end
