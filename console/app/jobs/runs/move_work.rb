module Runs
  # A move's run (TENANT-MOVE, ADR 0023 point 5, "The run, in order"), inside the apply job: one approval, three roots,
  # five steps, each recorded on the change (move_step) once done, so a run that stops is resumed from the first step not
  # done.
  #
  # 1. target_applied: the target's saved plan, which imports the VM and its record and moves its card to the target's
  #    port group in place. On the approved run the three roots are planned from main and the fingerprint must be the
  #    approved one; a failure leaves what the target's state holds under module.<vm> recorded (move_target_state), which
  #    decides between Revert and Abandon.
  # 2. forgotten: the source's saved plan, which only forgets module.<vm>.
  # 3. network_applied: the network project's, which moves the VM's egress rules, before it has its new address.
  # 4. restarted, addressed, dns: the guest restarted (unless it's already on the target's /28), its address awaited, and
  #    a plan targeted at its record applied, under the target's lock.
  # 5. done: its records move to the target tenant, the holds go and the change is applied, in one transaction.
  #
  # Each step's apply holds TerraformLock on the source, the target and the network project, in that order. A merge
  # takes the three roots' holds (RootHold) in its transaction, after the root checks once more. A resume (Resume, with a
  # second factor) re-plans what's left of the step's root, checks it against the move check and applies it; it refuses
  # when main changed a held root since the merge (a pull request merged by hand).
  module MoveWork
    extend ActiveSupport::Concern

    # How long a moving VM has to come back with an address on its tenant's /28, and how often the worker looks.
    MOVE_TIMEOUT = 15.minutes
    MOVE_POLL = 10.seconds

    private

    def execute_move(change, run, log)
      resume = run.parameters["resume"].present?
      move_run(change, run, log, resume)
    ensure
      moved_on(change, run, log)
    end

    def move_run(change, run, log, resume)
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        steps.start(:final_checks)
        move_blocked!(change) unless change.merged? # at once: no use waiting for CI to be refused after it
        await_checks!(change, run, log) # before merge_move! holds the three roots; it takes their turns too (ApplyJob#take_turn!)
        merged_now = merge_move!(change, log) unless change.merged?
        in_workspace(run) do |workspace|
          main = clone(log, workspace, depth: resume ? nil : self.class::HISTORY)
          run.update_columns(commit_sha: main)
          resume ? resumed(change, workspace, log) : approved_plans(change, run, log, workspace, main, merged_now)
          run_steps(change, log, resume)
          steps.done
        end
      end
    end

    # The approved run: the three roots planned from main, each checked (ChangeRequestWork#refuse_move_plan!), and the
    # fingerprint the approved one, or the new plan waits for a new approval. A rename's too, whose plan it returns.
    def approved_plans(change, run, log, workspace, main, merged_now)
      plan = plan_change(log, workspace, change, lock: true)
      run.update_columns(summary: plan.summary)
      reason = asks_again(change, plan, merged_now, main, log, workspace) or return plan

      waits_for_approval!(change, run, plan, head_sha: main, base_sha: nil, workspace:)
      raise Runs::Failure.new("needs_approval", "#{reason}: nothing was applied, and the new plan waits for approval")
    end

    # A resume: main mustn't have changed a held root since the merge, and each root gets a directory of its own.
    def resumed(change, workspace, log)
      paths = change.roots.map { Tenants::Roots.path(_1) }
      out = workspace.join("log")
      git(log).run([ "git", "log", "--format=%H", "#{change.merge_sha}..HEAD", "--", *paths ], env: base_env(workspace), chdir: workspace.join("repo").to_s, stdout_to: out.to_s)
      commits = out.read.split
      if commits.any?
        raise Runs::Failure.new("refused", "main changed #{paths.to_sentence} in #{commits.last[0, 7]} since the move merged (a pull request merged by hand): " \
                                           "resume refuses; review that commit, then revert it or finish the move by hand")
      end

      @root_workspaces = root_workspaces(workspace, change.roots)
      log.console("Resuming from step #{change.move_step_number}.")
    end

    # Takes the three roots' holds, after the root checks once more, then merges. The holds go again only when nothing can
    # have merged: a refusal before GitHub's merge was asked for, or GitHub saying the head moved. On any other error the
    # merge may have happened with its answer lost: the holds stay, and Plan again settles it (Runs::ProposeJob#recover_merge
    # lets them go if GitHub says it wasn't merged).
    def merge_move!(change, log)
      reason = begin
        ChangeRequest.transaction do
          RequestLock.take if change.kind == "rename" # no request that would name either of its names lands in between
          change.lock!
          blocked = { "rename" => -> { change.rename_refusal }, "volume_detach" => -> { ChangeRequest.hold_refusal(change.roots, except: change.id) } }.fetch(change.kind) { -> { move_blocked(change) } }.call || change.unfinished_takeover_refusal
          RootHold.take!(change, change.held_roots) unless blocked
          change.detach_step!("merging") if change.detach? && !blocked
          blocked
        end
      rescue ActiveRecord::RecordNotUnique
        "another #{change.kind == 'move' ? 'move' : 'change'} took one of its roots just now"
      end
      refuse_unmerged!(change, "#{reason.delete_suffix('.')}: nothing was merged") if reason

      @merge_asked = false
      begin
        merge!(change, log).tap { log.console("Holding #{change.held_roots.map { Tenants::Roots.path(_1) }.to_sentence} until the #{change.kind.delete_prefix('volume_')} is done.") }
      rescue Integrations::Github::HeadMoved
        RootHold.release!(change)
        raise
      rescue StandardError
        # Kept only when the merge may have happened: asked, and the change not refused back to waiting for approval
        # (GitHub's definite no, ApplyJob#merge!).
        change.reload
        RootHold.release!(change) unless change.merged? || (@merge_asked && !change.waiting_for_approval?)
        raise
      end
    end

    # Why the move can't take its three roots now, or nil: a hold on one, or another change open on one. Read only.
    def move_blocked(change)
      return ChangeRequest.hold_refusal(change.roots, except: change.id) if RootHold.on(change.roots)

      open = ChangeRequest.open_on(change.roots, except: change.id).first
      "Change ##{open.id} is open on #{open.planned_roots.find { change.roots.include?(_1) }.then { Tenants::Roots.label(_1) }}: finish it first" if open
    end

    def move_blocked!(change)
      reason = move_blocked(change) or return
      refuse_unmerged!(change, "#{reason.delete_suffix('.')}: nothing was merged")
    end

    STEPS = { 1 => :apply_target, 2 => :apply_source, 3 => :apply_network, 4 => :guest, 5 => :records }.freeze

    def run_steps(change, log, resume)
      @old_address = Instance.current.find_by(tenant: change.source_root, name: change.instance_name)&.ipv4
      (change.move_step_number..5).each { send(STEPS.fetch(_1), change, log, resume) }
    end

    # Step 1. A failure records what the target's state holds of the VM, for Revert or Abandon.
    def apply_target(change, log, resume)
      steps.start(:connect)
      step_apply(change, change.root, log, resume, "target_applied")
      log.console("Step 1 done: #{change.instance_name} and its DNS record are in #{change.target_label}'s state, and its card is on #{change.target_rail&.interface_name}.")
    rescue StandardError
      target_state!(change, log)
      raise
    end

    # Step 2, and a backstop: the source's state (read with the state key alone, never logged) must hold neither address.
    def apply_source(change, log, resume)
      steps.start(:release)
      step_apply(change, change.source_root, log, resume, "forgotten") do |dir, root|
        left = state_list(log, dir, root) & Generated::MoveFiles.addresses(change.instance_name)
        raise Runs::Failure.new("error", "#{change.source_label}'s state still holds #{left.to_sentence} after the forget: resume to forget it again") if left.any?
      end
      log.console("Step 2 done: #{change.source_label}'s root forgot #{change.instance_name}; nothing was destroyed.")
    end

    def apply_network(change, log, resume)
      steps.start(:outbound_rules)
      step_apply(change, Tenants::Roots::NETWORK, log, resume, "network_applied")
      steps.done(note: (:no_rules unless change.files.any? { _1.key?("access") }))
      log.console("Step 3 done: #{change.instance_name}'s egress rules are tenant #{change.target_label}'s.")
    end

    # Under the three roots' locks, in order: a resume re-plans the root and checks what's left; then its saved plan is
    # applied.
    def step_apply(change, key, log, resume, step)
      dir = @root_workspaces.fetch(key)
      root = root_dir(dir, key)
      move_locks(change) do
        if resume
          plan = terraform_plan(log, dir, root, lock: true)
          refuse_disk_changes!(plan)
          Runs::MoveCheck.new(change, first: false).check!(key => plan)
          unasked_power_off(change, plan)&.then { raise Runs::Failure.new("refused", "#{_1}: nothing more was changed") }
          log.console("#{Tenants::Roots.label(key)}: #{plan.summary}")
        end
        terraform_apply(log, dir, root)
        yield dir, root if block_given?
      end
      change.move_step!(step)
    end

    def move_locks(change, keys = [ change.source_root, change.root, Tenants::Roots::NETWORK ], &block)
      return yield if keys.empty?

      Runs::TerraformLock.hold(keys.first) { move_locks(change, keys.drop(1), &block) }
    end

    # What the target's state holds under module.<vm>, recorded under its lock: nothing lets Revert be offered.
    def target_state!(change, log)
      dir = @root_workspaces&.fetch(change.root, nil) or return
      held = Runs::TerraformLock.hold(change.root) { state_list(log, dir, root_dir(dir, change.root)) }.select { _1.start_with?("module.#{change.instance_name}.") }
      change.update_columns(move_target_state: held, move_checked_at: Time.current)
      log.console(held.empty? ? "#{change.target_label}'s state holds nothing of #{change.instance_name}: Revert is offered." :
                                "#{change.target_label}'s state holds #{held.to_sentence}: Resume, or Abandon, which removes exactly those, then Revert.")
    rescue StandardError => e
      change.update_columns(move_target_state: nil, move_checked_at: nil) # not known: Abandon reads it again
      log.console("Couldn't read #{change.target_label}'s state (#{e.class.name.demodulize}): Abandon reads it again before removing anything.")
    end

    # Step 4: the restart (unless its guest is already on the target's /28: a mapped ADR 0021 tenant's VM, or a resume
    # after the restart), its address, then its record.
    def guest(change, log, _resume)
      name = change.instance_name
      rail = change.target_rail
      raise Runs::Failure.new("error", "tenant #{change.target_label} isn't ready any more: #{name}'s card moved, but nothing else was done") unless rail&.ready?

      unless %w[addressed dns].include?(change.move_step)
        steps.start(change.move_step == "restarted" ? :new_address : :restart_instance)
        guest = guest_reader
        address = moved_address(guest, name, rail)
        if address.nil? && %w[network_applied carded].include?(change.move_step)
          restart(guest, name, log)
          change.move_step!("restarted")
        elsif %w[network_applied carded].include?(change.move_step)
          steps.done(note: :there_already)
        end
        steps.start(:new_address)
        address ||= wait_for_address(guest, name, rail, log)
        log.console("#{name} has #{address} on tenant #{rail.tenant_name}'s #{rail.cidr}.")
        note_new_address!(change, name, address) if change.moves_rail?
        change.move_step!("addressed")
      end
      read_address_again(change, name, rail) if change.moves_rail? && change.move_step == "addressed"
      steps.start(:dns_name) unless change.move_step == "dns"
      dns(change, log, name) unless change.move_step == "dns"
      change.note_rail_move!(dns_at: Time.current.utc.iso8601) if change.moves_rail? && change.move_step != "dns"
      change.move_step!("dns")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "the worker couldn't read #{name} over the vSphere API (#{log.mask(e.message)}): resume once it can")
    end

    # An address Kea hands out on the tenant's /28: never its network, gateway or broadcast address.
    def moved_address(guest, name, rail)
      first, last = rail.pool_range
      guest.ipv4(name)&.then { (first.to_i..last.to_i).cover?(IPAddr.new(_1).to_i) ? _1 : nil }
    end

    # Restarting needs VirtualMachine.Interact.Reset (owner, 2026-12-12), which the VM account may still lack: then the
    # owner restarts it by hand, and the worker waits all the same. A VM vSphere doesn't find by name can't come back.
    def restart(guest, name, log)
      raise Runs::Failure.new("error", "vSphere has no VM named #{name} to restart: its network card moved; find it, then resume") unless guest.reboot(name)

      log.console("Restarting #{name} so it asks the tenant's DHCP for an address.")
    rescue VsphereGuestinfo::Error => e
      steps.noted(:restart_by_hand)
      log.console("vSphere wouldn't restart #{name} (#{log.mask(e.message)}): restart it by hand now; the worker waits for its new address.")
    end

    def wait_for_address(guest, name, rail, log)
      deadline = monotonic + MOVE_TIMEOUT.to_i
      loop do
        pause(MOVE_POLL)
        found = moved_address(guest, name, rail) and return found
        next if monotonic < deadline

        log.console("Still no address in #{rail.cidr}: #{name} is on #{rail.interface_name}.")
        raise Runs::Failure.new("error", "#{name} has no address on #{rail.cidr} after #{MOVE_TIMEOUT.in_minutes.to_i} minutes: check that its network uses " \
                                         "DHCP, not a static address, that the uplink carries VLAN #{rail.vlan_id} and that Kea serves #{rail.interface_name}, then resume")
      end
    end

    # A resume may come long after the address was read, and DHCP may have given it another since.
    def read_address_again(change, name, rail)
      address = moved_address(guest_reader, name, rail)
      note_new_address!(change, name, address) if address
    end

    # What lets others in to it would let them in to the other one, if both had it.
    def note_new_address!(change, name, address)
      other = Instance.current.where(ipv4: address).where.not(tenant: change.root, name:).order(:name).first
      raise Runs::Failure.new("error", "#{name} reports #{address}, which #{other.name} has: nothing more was changed; see which of them really has it, refresh, then resume") if other

      change.note_rail_move!(new_address: address)
    end

    def guest_reader = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! || raise(Runs::Ended) })

    # The record must end at the address it got: until then OPNsense can't follow its name there (RAILS-MOVE), and nothing opens.
    def refuse_other_address!(change, name, plan)
      content = plan.resources_of("cloudflare_record").find { |address, _| address.start_with?("module.#{name}.cloudflare_record.this") }&.last.to_h["content"]
      wanted = change.rail_move["new_address"]
      return if content.present? && content == wanted

      raise Runs::Failure.new("error", "#{name} has #{wanted}, but its DNS record would #{content.present? ? "say #{content}" : "have an address that isn't known"}: nothing more was changed; resume once vSphere reports the new address")
    end

    # The record's plan (ADR 0021 section 4's second plan), targeted and under the target's lock: only that record's
    # content may change, as its address did.
    def dns(change, log, name)
      dir = @root_workspaces.fetch(change.root)
      root = root_dir(dir, change.root)
      Runs::TerraformLock.hold(change.root) do
        plan = terraform_plan(log, dir, root, lock: true, target: "module.#{name}.cloudflare_record.this")
        record = /\Amodule\.#{Regexp.escape(name)}\.cloudflare_record\.this(?:\[0\])?\z/
        other = plan.managed_changes.reject do |rc|
          record.match?(rc["address"]) && rc.dig("change", "actions") == %w[update] && Runs::MoveCheck.record_beyond(rc, %w[content]).empty?
        end.map { _1["address"] }
        if other.any?
          raise Runs::Failure.new("refused", "the plan for #{name}'s DNS record also changes #{other.first(3).to_sentence}: nothing more was applied; resume once it doesn't")
        end
        refuse_other_address!(change, name, plan) if change.moves_rail?
        next log.console("#{name}'s DNS record already has its new address.") if plan.resource_actions.empty?

        terraform_apply(log, dir, root)
        log.console("Applied #{name}'s DNS record.")
      end
    end

    # Step 5: the console's records keyed by tenant move to the target, the holds go and the change is applied, all or
    # none (Instance.move_records!). Runs and changes keep the tenant they ran in; backups in the bucket are keyed by the
    # VM's name.
    def records(change, log, _resume)
      steps.start(:move_records)
      name, from, to = change.instance_name, change.source_root, change.root
      ChangeRequest.transaction do
        Instance.move_records!(name:, from:, to:)
        RootHold.release!(change)
        change.update!(state: "applied", move_step: "done")
      end
      log.console("Step 5 done: #{name}'s instance, services, backup policy and history, service checks, sizes and PostgreSQL reads are tenant #{change.target_label}'s. " \
                  "The holds on #{change.roots.map { Tenants::Roots.path(_1) }.to_sentence} are lifted.")
      log.console("Update anything that still holds #{@old_address || "#{name}'s old address"}: #{MoveRequest::HOLDERS.to_sentence}. OPNsense's host alias follows " \
                  "the DNS record within its time to live (an hour), so grants to #{name} catch up by #{(Time.current + 1.hour).utc.strftime('%H:%M')} UTC.")
    end

    # After the run, whatever its end: the instances refreshed in both roots; once done, the tidy change proposed and,
    # for a VM with docker, a services_restart run started (MOVE-RESTARTS-SERVICES). Each in its own rescue, so one
    # failing never skips the next. A failure here is only logged: the move is as far as it got, and stays done.
    def moved_on(change, run, log)
      next_step(log, "Couldn't take the move's next step (%s); the change's page offers it again.") do
        change.reload
        Runs.refresh_plans!(roots: [ change.root, change.source_root ], actor: Audit::SYSTEM) if change.merged?
      end
      return unless change.applied?

      next_step(log, "Couldn't take the move's next step (%s); the change's page offers it again.") do
        tidy = change.propose_tidy!(actor: run.starter)
        log.console("Change ##{tidy.id} deletes import_#{change.instance_name}.tf and removed_#{change.instance_name}.tf: approve it once both plans show no changes. " \
                    "Until it's applied, #{change.instance_name} can't be resized or retired.")
      end
      next_step(log, "Couldn't start the restart of #{change.instance_name}'s services (%s): start it from its Services tab.") { restart_services(change, run, log) }
    end

    # The follow-up run that restarts the VM's Docker and containers on its new network, when its services file lists
    # docker; never a move step, and its failure never reopens the move.
    def restart_services(change, run, log)
      name = change.instance_name
      return unless InstanceService.find_by(tenant: change.root, name:)&.services.to_h.key?("docker")

      steps.follows(:restart_containers)
      restart = Runs.restart_services!(tenant: change.root, name:, actor: run.starter)
      steps.following(:restart_containers, restart, root: change.root, instance: name)
      log.console(restart ? "Restarting #{name}'s Docker and its long-lived containers so they take tenant #{change.target_label}'s network settings: run ##{restart.id}." :
                            "A restart of #{name}'s services is already on its way.")
    end

    def next_step(log, said)
      yield
    rescue StandardError => e
      log.console(format(said, e.class.name.demodulize))
      Rails.error.report(e, handled: true, source: "runs")
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def pause(seconds) = sleep(seconds)
  end
end
