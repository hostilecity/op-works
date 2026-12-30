module Runs
  # Applies an approved change (P2-APPROVE-APPLY, FR-S.2, ADR 0001). Merges its pull request if CI passed and its head
  # is the approved commit (waiting first while CI runs, holding nothing and parked between looks: await_checks!), then
  # plans the merged commit on main and applies only when the plan's fingerprint is the approved one and, once main has
  # moved under it, everything the plan rests on is the same too (Runs::MainMoved). Otherwise the new plan waits for a new approval and nothing is applied. One apply at a time per
  # Terraform root: Solid Queue's concurrency limit queues the others (await_checks! keeps that order while one waits,
  # parked), the apply holds each root's TerraformLock, and Terraform's state lock is the backstop (FR-S.1).
  #
  # A tenant's first change spans two roots (ADR 0021 section 5): both are planned, their combined fingerprint must be
  # the approved one, and the host root is applied before the network project, holding both roots' locks. Its run is
  # the network project's, so its concurrency limit is the network project's; only tenant changes apply the host root.
  # Then the worker assigns the tenant's interface in a run of its own (Runs::TenantAssignJob). A tenant's second change
  # applied, the tenant is ready. Since TENANT-CREATE, change 1 also applies the tenant's own root, first, under its lock
  # too: its plan shows no changes, so its apply only writes the root's first, empty state (ChangeRequest#roots says why
  # first); then the root is written (Tenant#root_written!). Write its root applies that root alone.
  #
  # A move across Terraform states (TENANT-MOVE) runs its five steps here (Runs::MoveWork), and a resume (resume: move)
  # goes on from the first step not done. While a move holds a root (RootHold), every other change's apply on it is
  # refused, but its own revert's; a revert applied lifts the holds and supersedes its move.
  #
  # A volume's Detach (VOLUME-DELETE-ATTACHED) runs here (Runs::DetachWork), holding its root from its merge until it is done.
  #
  # A rename (INSTANCE-RENAME) runs its steps here too (Runs::RenameWork), Terraform's and Ansible's, holding its roots alike.
  #
  # A legacy tenant's deletion (LEGACY-TENANT-DELETE) has nothing to apply: before its merge, its refusals, main's folder
  # (the same tree as the approved plan's commit), its state and its plan are all checked again, holding the root's
  # lock through the merge; once merged it's applied, and the tenant marked deleted.
  class ApplyJob < RunJob
    include TerraformWork
    include ChangeRequestWork
    include MainMoved
    include MoveWork
    include RailMoveWork
    include VolumeSequence
    include RenameWork
    include DetachWork

    job_type "apply"
    CHANGE_STATE = "applying"
    parameter :change_request, :change_request, state: %w[applying]
    # A move's Resume (MoveChange#resume!), or a rename's Try again once nothing of it is left to plan
    # (RenameChange#retry_rename!): from its first step not done, without a new approval.
    parameter :resume, :choice, in: %w[move rename], optional: true
    # Longer than any apply can run (its commands' timeouts together), so the limit never lapses mid-apply.
    limits_concurrency to: 1, key: ->(run_id) { "apply:#{Tenants::Roots.path(Run.find(run_id).root)}" }, duration: 8.hours

    HISTORY = 50 # commits cloned: enough to read the merge commit's parent
    # Waiting for CI before the merge (owner, 2026-12-14): a change approved moments after its pull request opened finds
    # CI still running, which takes some minutes. Looked at every CI_POLL, the run parked in between (Runs::Parked), so
    # no worker thread waits; given up after CI_WAIT, or after CI_START_WAIT when no required workflow has a run at all.
    CI_POLL = 30.seconds
    CI_WAIT = 30.minutes
    CI_START_WAIT = 10.minutes

    def execute(run, log)
      change = change_request(run)
      return execute_move(change, run, log) if change.kind == "move"
      return execute_rename(change, run, log) if change.kind == "rename"
      return execute_rail_move(change, run, log) if change.moves_rail?
      return execute_detach(change, run, log) if change.detach?
      return execute_root_deletion(change, run, log) if change.kind == "tenant_root"

      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        steps.start(:final_checks)
        if change.kind == "resize" && change.needs_power_off && MoveRequest.console_named?(change.root, change.instance_name) # before the merge
          raise Runs::Failure.new("refused", "#{change.instance_name} runs the console: a resize would power it off mid-apply. Nothing was applied")
        end
        restore_power!(change, log) # an instance an earlier run powered off for a Grow (Runs::VolumeSequence)
        refuse_held!(change) # at once, and again once CI has passed: a move may have taken the root meanwhile
        await_checks!(change, run, log)
        refuse_held!(change)
        recheck_removable!(change, run, log)
        refuse_taken_names!(change, log)
        change.put_back_refusal&.then { refuse_unmerged!(change, "#{_1.delete_suffix('.')}. Nothing was done") }
        change.stranger_refusal&.then { refuse_unmerged!(change, "#{_1} Nothing was merged") }
        change.rebuild_system_refusal&.then { refuse_unmerged!(change, "#{_1} Nothing was merged") }
        refuse_stuck_request!(change) unless change.merged?
        refuse_stuck_disk!(change, run, log) unless change.merged?
        recheck_reach!(change, log)
        refuse_unfinished_takeover_unmerged!(change, run, log)
        unmount_before_merge!(change, run, log) unless change.merged? # a volume's Delete (Runs::VolumeSequence)
        merged_now = remounting_unmerged(change, log) { merge!(change, log) } unless change.merged? || change.of_main?

        in_workspace(run) do |workspace|
          main = clone(log, workspace, depth: HISTORY)
          run.update_columns(commit_sha: main)
          plan = on_main { plan_change(log, workspace, change, lock: true) }
          run.update_columns(summary: plan.summary)
          next as_it_was(change, log) if as_it_should_be?(change, plan)

          if (reason = asks_again(change, plan, merged_now, main, log, workspace))
            waits_for_approval!(change, run, plan, head_sha: main, base_sha: nil, workspace:)
            raise Runs::Failure.new("needs_approval", "#{reason}: nothing was applied, and the new plan waits for approval#{unmounted_note(change)}")
          end

          refuse_stuck_volumes!(change, plan.new_volume_files)
          open_reach!(change, log) # before anything of its own
          (change.removes_key? || change.removes_common_key? ? :drop_key : APPLY_STEP[change.kind])&.then { steps.start(_1) } unless change.puts_back_several?
          make_volume_folders!(change, plan.new_volume_files, log)
          @found_off = plan.found_off
          Runs.owe_stops!(change, @found_off) # kept, so a worker killed during the apply leaves none on
          volume_apply(change, run, log, workspace, plan) { apply_roots(log, workspace, change.roots) }
          services_plan_hash = request_services_plan(change, log, workspace)
          LAST_STEP[change.kind]&.then { steps.start(_1) }
          ChangeRequest.transaction do # a revert's holds and its move go with it, all or none
            change.update!(state: "applied", guest_grows_disk: grows_disk?(change, workspace), services_plan_hash:)
            reverted(change, log) if change.kind == "revert"
            ChangeRequest.end_moves_of!(change, actor: Audit::SYSTEM) if change.kind == "retire"
            ChangeRequest.settle_renames!(rebuilt: [ change.root, change.instance_name ]) if change.kind == "rebuild" # it starts with its own name
            change.stopped_takeovers_retired.each { _1.superseded!(by: change, actor: run.starter) }
            list_saved(change, run, log)
            ExposeRequest.exposure_applied!(change) if change.exposure
          end
          steps.done
          made_with_on_instance(change)
          InstanceKey.saved!(change)
          log.console("Applied #{main[0, 7]}.")
        end
      end
      refresh(change, log) unless change.kind == "tenant"
      install_services(change, log)
      mount_volumes(change, log)
      grow_system_disk(change, log)
      measure_disks(change, log)
      put_deploy_key(change, log)
      put_personal_key(change, log)
      retire_fleet_host(change, run, log)
      end_connections(change, log)
      tenant_next(change, run, log)
      tenant_egress_lost(change, log)
      exposures_retired(change, log)
      maintenance_ended(change, log)
    ensure
      left_off(change, log) unless @found_off.nil?
    end

    # A change's step once Final checks is done (CHANGE-STEPS), for a kind with one apply. A volume's Grow and Delete and a
    # rebuild have theirs in Runs::VolumeSequence, a move in Runs::MoveWork, and a kind whose roots are each a step in
    # roots_applied.
    APPLY_STEP = { "request" => :create_instance, "resize" => :resize_instance, "retire" => :delete_instance, "volume_add" => :attach_volume, "volume_attach" => :attach_volume, "access" => :update_firewall,
                   "access_migrate" => :update_firewall, "tidy" => :tidy_up, "revert" => :put_files_back, "put_back" => :put_back, "deploy_key" => :save_key, "ssh_key" => :save_key }.freeze
    # One that is the console's own record, after the apply.
    LAST_STEP = { "revert" => :release_hold, "access_list" => :save_list }.freeze

    private

    # The steps this run takes, recorded beside them (Runs::StepRecorder): it never raises, and nothing waits for it.
    def steps = @steps ||= Runs::StepRecorder.new(@run)

    # Put it back, when all of it was put back since the approval.
    def as_it_was(change, log)
      nothing_to_put_back!(change, log)
      steps.done
    end

    # A root's own step, where a change's roots are each one.
    def root_step(change, key)
      case change.kind
      when "access_control", "access_list" then steps.start(:update_access, subject: key)
      when "tenant" then steps.start(tenant_root_step(change, key))
      when "put_back" then steps.start(:put_back, subject: key) if change.puts_back_several?
      end
    end

    def tenant_root_step(change, key)
      deleting = change.tenant_step == "remove"
      return deleting ? :delete_host_network : :host_network if Tenants::Roots.host?(key)
      return :prepare_tenant unless key == Tenants::Roots::NETWORK

      { "create" => :firewall_network, "assign" => :tenant_rules, "drop" => :remove_tenant_rules, "remove" => :delete_firewall_network }.fetch(change.tenant_step)
    end

    # The first thing an apply does to anything is recorded before it is done (ChangeRequest#touched!): here every
    # Terraform apply, and a volume's disconnect, a shutdown and a play where they start.
    def terraform_apply(...)
      change_request(@run).touched!
      super
    end

    # A tenant deletion's last change, before its merge deletes the root's files: the propose run's checks again, on main
    # as it is now (ChangeRequestWork#check_tenant_removable!), since the tenant's root may have changed by hand since.
    # Refused, nothing is merged and the change waits again, to be rejected or approved once the root is empty.
    def recheck_removable!(change, run, log)
      refuse_passed_on!(change)
      return unless change.kind == "tenant" && !change.merged? && (change.tenant_rail ? %w[drop remove].include?(change.tenant_step) : change.tenant_step == "remove")

      in_workspace(run) do |workspace|
        clone(log, workspace)
        refuse_used_rail!(change, workspace)
        check_tenant_removable!(change, workspace, log)
      end
    rescue Runs::Final
      raise
    rescue Runs::Failure => e
      refuse_unmerged!(change, e.message)
    end

    def execute_root_deletion(change, run, log)
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        raise Runs::Failure.new("refused", "it's merged already: Plan again it from its page") if change.merged?

        steps.start(:final_checks)
        refuse_held!(change)
        await_checks!(change, run, log) # before the root's lock, which the merge is made under
        refuse_held!(change)
        in_workspace(run) do |workspace|
          merge_root_deletion!(change, run, log, workspace)
          steps.start(:delete_tenant)
          remote_git(log, workspace, [ "git", "fetch", "--quiet", "--depth=1", "origin", change.merge_sha ], chdir: workspace.join("repo").to_s)
          # The merged commit itself must have no folder left: main may have moved between the tree check and the merge.
          settle_root_deletion!(change, run.starter, workspace, log, revision: change.merge_sha)
          steps.done
        end
      end
    end

    # Its checks again, unmerged: refused, nothing is merged and the change waits again with its plan.
    def merge_root_deletion!(change, run, log, workspace)
      reason = change.root_deletion_refusal
      refuse_unmerged!(change, "#{reason.delete_suffix('.')}; nothing was merged") if reason

      main = clone(log, workspace, depth: HISTORY)
      run.update_columns(commit_sha: main)
      refuse_root_moved!(change, workspace, log, main)
      Runs::TerraformLock.hold(change.root) do
        plan = check_root_deletion!(change, run, workspace, log, locked: true)
        refuse_unmerged!(change, "main's plan of #{Tenants::Roots.label(change.root)} isn't the approved one; nothing was merged") unless plan.approved_as?(change.approved_plan_hash)
        merge!(change, log)
      end
    rescue Runs::Failure => e
      raise if e.is_a?(Runs::Final) || change.reload.merged? || change.waiting_for_approval? # a conflict ends it for good (CHANGE-PR-CLEANUP)

      refuse_unmerged!(change, e.message)
    end

    # The folder on main must be the one the approved commit deletes: the same tree as on the commit's parent. Anything
    # added or changed in it since would be left behind by the merge, or conflict with it.
    def refuse_root_moved!(change, workspace, log, main)
      folder = Tenants::Roots.path(change.root)
      now, approved = [ main, change.approved_base_sha ].map { tree_id(log, workspace, "#{_1}:#{folder}") }
      return if now && now == approved

      unless approved
        refuse_unmerged!(change, "the approved plan's commit #{change.approved_base_sha.to_s.first(7)} isn't in main's last #{HISTORY} commits, so its folder can't be compared: " \
                                 "reject this change and delete it again; nothing was merged")
      end
      refuse_unmerged!(change, "#{folder} on main isn't as it was when the deletion was planned: reject this change and delete it again; nothing was merged")
    end

    # Applies each root's saved plan in order, holding every root's lock from before the first apply to after the last,
    # so no other apply lands in between.
    def apply_roots(log, workspace, keys, held = [])
      return roots_applied(log, workspace, held) if keys.empty?

      Runs::TerraformLock.hold(keys.first) { apply_roots(log, workspace, keys.drop(1), held + [ keys.first ]) }
    end

    def roots_applied(log, _workspace, keys)
      keys.each do |key|
        root_step(change_request(@run), key)
        dir = @root_workspaces.fetch(key)
        terraform_apply(log, dir, root_dir(dir, key))
        log.console("Applied #{Tenants::Roots.path(key)}.") if keys.size > 1
      end
    end

    # Another change's apply on a root a move holds (TENANT-MOVE) is refused, naming the move; the move's own revert
    # isn't. Unmerged, the change waits again with its plan.
    def refuse_held!(change)
      return if change.puts_back_several? # a held tenant is left out (Runs::SeveralPlans)

      hold = RootHold.on(change.planned_roots)
      return unless hold && [ change.id, change.move_change_request_id ].exclude?(hold.change_request_id)

      message = hold.refusal
      change.merged? ? raise(Runs::Failure.new("refused", message)) : refuse_unmerged!(change, "#{message}; nothing was merged")
    end

    # An allow list's save, or the last address's removal, applied in every root (ADR 0025): the list's addresses are the
    # new ones from now on, audited with the ones before. Until now the hourly plans used the old ones.
    def list_saved(change, run, log)
      values = change.access_list or return
      list = AccessAllowList.find_by(name: values["name"]) or return log.console("Allow list #{values['name']} is gone: nothing to save.")

      list.save_addresses!(values["addresses"], actor: run.starter, change:)
      log.console("Allow list #{list.name} now has #{values['addresses'].size} #{'address'.pluralize(values['addresses'].size)}.")
    end

    # A revert applied: its move's holds lift, and the move is superseded by it (ADR 0023 point 5, "Revert and abandon").
    def reverted(change, log)
      move = change.move_change_request
      RootHold.release!(move)
      move.update!(state: "superseded")
      log.console("Move ##{move.id} is reverted: #{change.instance_name} stays in #{change.source_label}, and the holds on its three roots are lifted.")
    end

    # A retired VM in a tenant may hold some of its tenant's egress (MoveRequest.tenant_egress_of): its access file's
    # removal, opened beside the retire, takes that egress from the whole tenant. Said here and in the Retire dialog.
    def tenant_egress_lost(change, log)
      return unless change.kind == "retire" && change.applied?

      instance = Instance.find_by(tenant: change.root, name: change.instance_name) or return
      lost = RetireRequest.new(instance:).tenant_egress
      return if lost.empty?

      log.console("Tenant #{Tenant.by_key(change.root)&.network_tenant&.name || Tenants::Roots.name_of(change.root)} loses egress to #{RetireRequest.egress_words(lost)} when #{instance.name}'s access file is removed: " \
                  "add it on another of its instances once that's applied.")
    end

    # A retired VM's exposed ports go once the retire is applied (ACCESS-PORTS): its tenant's rules lost it in the change
    # opened beside the retire.
    def exposures_retired(change, log)
      return unless change.kind == "retire" && change.applied?

      instance = Instance.find_by(tenant: change.root, name: change.instance_name) or return
      gone = instance.port_exposures.delete_all
      log.console("#{instance.name}'s #{gone == 1 ? 'exposed port is' : "#{gone} exposed ports are"} removed with it.") if gone.positive?
      # The change opened beside the retire that takes it out of its tenant's rules (RetireRequest#leave_rules): until
      # it's applied, the tenant's rules still name it.
      companion = ChangeRequest.where(kind: "access").where("title LIKE ?", "Take #{ChangeRequest.sanitize_sql_like(instance.name)} out of %").where("id > ?", change.id).order(:id).first
      return if companion.nil? || companion.applied?

      log.console("Warning: change ##{companion.id}, which takes #{instance.name} out of its tenant's rules, isn't applied yet (#{companion.state.humanize(capitalize: false)}): " \
                  "until it is, those rules still name #{instance.name}. Approve it, or Plan again it from its page.")
    end

    # Maintenance (INSTANCE-MAINTENANCE): a retired tunnel's page went with it, and an instance made under a name that is still
    # in maintenance somewhere, a retired one's, never starts in it. A failure is only logged: the instance's page says what
    # its tunnels show, and turns it off.
    def maintenance_ended(change, log)
      return unless change.applied? && %w[retire request].include?(change.kind)

      if change.kind == "retire"
        Instance.where(tenant: change.root, name: change.instance_name).find_each { Maintenance.tunnel_gone!(_1) }
      elsif Maintenance.end_for_new!(change.instance_name).any?
        log.console("Turning off maintenance for #{change.instance_name}, which an earlier instance of the name was in.")
      end
    rescue StandardError => e
      log.console("Couldn't end maintenance for #{change.instance_name} (#{e.class.name.demodulize}): its page says what its tunnels show.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # After a tenant's change: its first starts the interface's assignment, its second makes it ready (ADR 0021
    # section 5). A failure to start the assignment is only logged: the change is applied, and the tenant's page offers it.
    def tenant_next(change, run, log)
      return unless change.kind == "tenant" && change.applied?

      tenant = Tenant.by_key(change.tenant_key) or return
      return rail_drop_next(tenant, change, run, log) if change.tenant_rail && change.tenant_step != "create" && change.tenant_step != "assign"
      return deletion_next(tenant, change, run, log) if %w[drop remove].include?(change.tenant_step)

      log.console("Tenant #{tenant.name}'s root #{tenant.root} is written, with its first, empty state.") if tenant.root_written!(change)
      return if change.tenant_step == "root"

      if change.tenant_step == "assign"
        # Only the tenant's own change 2, for the interfaces it recorded, makes it ready: each rail that it has rules for.
        ready = tenant.rails_ready!(change)
        return if ready.empty?

        log.console("Tenant #{tenant.name} is ready#{" on #{ready.map(&:label).to_sentence}" if tenant.several_rails?}.")
      elsif assignment_started?(tenant, run, change)
        names = change.tenant_rail ? [ TenantRail.interface_name(change.tenant_rail) ] : tenant.all_rails.map(&:interface_name)
        log.console("Assigning #{names.to_sentence}'s #{names.many? ? 'interfaces' : 'interface'} in OPNsense in a run of its own.")
      end
    rescue StandardError => e
      log.console("Couldn't take the tenant's next step (#{e.class.name.demodulize}); the tenant's page offers it again.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    def assignment_started?(tenant, run, change)
      steps.follows(:assign_interface)
      started = tenant.start_assignment!(actor: run.starter, rail: tenant.all_rails.find { _1.key == change.tenant_rail })
      steps.following(:assign_interface, started, root: tenant.key)
      started
    end

    # The same for one rail of a tenant that stays (RailDrop).
    def rail_drop_next(tenant, change, run, log)
      drop = RailDrop.of(change) or return
      return unless drop.rail.dropping? && drop.rail.drop_change_request_id == change.id

      steps.follows(:unassign_interface) if change.tenant_step == "drop"
      result = Tenant.transaction { drop.advance!(actor: run.starter) }
      steps.following(:unassign_interface, result, root: tenant.key) if change.tenant_step == "drop"
      log.console(result == :cleared ? "#{tenant.name}'s #{drop.rail.posture} rail is dropped: VLAN #{drop.rail.vlan_id} and #{drop.rail.cidr} are free again." : "Unassigning #{drop.rail.interface_name}'s interface in OPNsense in a run of its own.")
    end

    # A deleting tenant's own change applied (part 5): its rules gone (drop), the worker unassigns its interface; its VLAN
    # device and port group gone (remove), the row goes, freeing its VLAN ID and /28.
    def deletion_next(tenant, change, run, log)
      return unless tenant.state == "deleting" && tenant.delete_change_request_id == change.id

      steps.follows(:unassign_interface) if change.tenant_step == "drop"
      result = Tenant.transaction { tenant.advance_deletion!(actor: run.starter) }
      steps.following(:unassign_interface, result, root: tenant.key) if change.tenant_step == "drop"
      log.console(result == :cleared ? "Tenant #{tenant.name} is deleted: #{tenant.all_rails.map { "VLAN #{_1.vlan_id} and #{_1.cidr}" }.to_sentence} are free again." :
                                       "Unassigning #{tenant.all_rails.map(&:interface_name).to_sentence}'s #{tenant.several_rails? ? 'interfaces' : 'interface'} in OPNsense in a run of its own.")
    end

    # A request with services (SERVICES-MARKETPLACE): once the VM is created, the worker installs them with Ansible from
    # main (Runs::ServiceInstallJob). The VM stays created whatever it finds; a failure to start it is only logged, and
    # the VM's Services tab retries it.
    def install_services(change, log)
      return unless change.kind == "request" && change.applied? && change.services_file

      steps.follows(:install_services)
      started = Runs.install_services!(change:, actor: Audit::SYSTEM)
      steps.following(:install_services, started, root: change.root)
      log.console("Installing #{change.instance_name}'s services with Ansible, in a run of its own.")
    rescue StandardError => e
      log.console("Couldn't start the install of #{change.instance_name}'s services (#{e.class.name.demodulize}); Retry on its Services tab starts it.")
    end

    # An Add or an Attach (VOLUME-DISKS): once Terraform attached the disk, the volumes step formats a blank one and mounts
    # it (Runs::VolumesJob). After an attached volume's Grow, it grows the filesystem online. The disk stays attached
    # whatever it finds; a failure to start it is only logged.
    def mount_volumes(change, log)
      return rebuilt(change, log) if change.kind == "rebuild"

      # A request with volumes too (owner, 2026-12-21): cloud-init mounts them at first boot, and the run shows whether it did.
      requested = change.kind == "request" && Array(change.files.first.dig("write", "volumes")).any?
      return unless (ChangeRequest::VOLUME_KINDS.include?(change.kind) || (change.kind == "volume_grow" && change.attached_volume?) || requested) && change.applied?
      # An instance a Grow found off and left off (Runs::VolumeSequence): Ansible can't reach it. The change says its
      # filesystem isn't grown (owner, 2026-12-21): its Disks tab shows it with Grow filesystem, and the first plan that sees the
      # instance running starts the volumes run once (Runs::PlanJob#grow_filesystems).
      if @volume_left_off
        filesystem_ungrown!(change)
        return log.console("#{@volume_left_off} is off, so no volumes run was started: the first plan that sees it running starts one, and its Disks tab offers Grow filesystem.")
      end

      follow = VOLUMES_STEP.fetch(change.kind)
      steps.follows(follow)
      started = Runs.mount_volumes!(tenant: change.root, name: change.instance_name, actor: Audit::SYSTEM)
      steps.following(follow, started, root: change.root, instance: change.instance_name)
      return log.console("A volumes run is already on its way for #{change.instance_name}, so no other was started: if a volume isn't mounted once it ends, Retry it from its run.") unless started

      log.console("Mounting #{change.instance_name}'s volumes with Ansible, in a run of its own.")
    rescue StandardError => e
      log.console("Couldn't start the volumes step on #{change.instance_name} (#{e.class.name.demodulize}); retry it from its run.")
    end

    # A system disk's Grow, before its merge (SYSTEM-DISK-GROW): what is behind its root filesystem now, as the daily check
    # may not have looked yet. One that couldn't be grown stops here, with nothing done. An instance that is off or can't be
    # asked goes on: its filesystem's own run says what became of it, and leaves swap alone unless the approval said it moves.
    def refuse_stuck_disk!(change, run, log)
      return unless change.grows_system_disk? && @credentials["vm_access"]

      instance = Instance.current.find_by(tenant: change.root, name: change.instance_name)
      return unless instance&.running?

      reading = in_workspace(run) do |workspace|
        clone(log, workspace)
        Runs::SystemDiskAnsible.new(run:, credentials: @credentials, ssh_user: @ssh_user).read(log, workspace, change.root, change.instance_name)
      rescue Runs::Final
        raise
      rescue Runs::Failure => e
        log.console("#{e.message.upcase_first.delete_suffix('.')}.")
        nil
      end
      return log.console("Couldn't read what is on #{change.instance_name}'s disk: it grows, and its filesystem's own run says whether that did.") unless reading

      SystemDisk.record!(tenant: change.root, name: change.instance_name, reading:)
      refuse_unmerged!(change, "#{change.instance_name}'s filesystem couldn't be grown: #{reading['why']}. Nothing was changed") if reading["why"]
      return if change.moves_swap || !SystemDisk.new(instance.reload).moves_swap?

      # Not known when it was asked for, so the approval didn't say it.
      change.update_columns(moves_swap: true)
      refuse_unmerged!(change, "#{SystemDisk::MOVES_SWAP}. Nothing was changed yet: approve it to go on")
    end

    # Once it is applied, its partition and filesystem are grown, in a run of their own (Runs::SystemDiskJob). A failure to
    # start it is only logged: Try again on the change's page starts it.
    def grow_system_disk(change, log)
      return unless change.grows_system_disk? && change.applied?

      steps.follows(:grow_root)
      started = Runs.grow_system_disk!(tenant: change.root, name: change.instance_name, actor: Audit::SYSTEM, keep_swap: !change.moves_swap)
      steps.following(:grow_root, started, root: change.root, instance: change.instance_name)
      log.console(started ? "Growing #{change.instance_name}'s filesystem with Ansible, in a run of its own." : "#{change.instance_name}'s filesystem is already being grown, in a run from before this: try it again once that ends.")
    rescue StandardError => e
      log.console("Couldn't start growing #{change.instance_name}'s filesystem (#{e.class.name.demodulize}): try it again from the change's page.")
    end

    # A request's instance (Runs::SizeCheckJob): its use shows on Disks at once, and the console has logged in to it, which a
    # rename needs. It takes its turn after its volumes and services runs, on the same key, and isn't a step of the change:
    # the instance is made, whatever it finds.
    def measure_disks(change, log)
      return unless change.kind == "request" && change.applied?

      Runs.check_sizes!(tenant: change.root, name: change.instance_name, actor: Audit::SYSTEM)
      log.console("Measuring #{change.instance_name}'s disks, in a run of its own.")
    rescue StandardError => e
      log.console("Couldn't start the measuring of #{change.instance_name}'s disks (#{e.class.name.demodulize}): the daily check does it.")
    end

    # The deploy key of an instance that was there goes on it (InstanceKey). A change from before a key was one instance's promised its
    # tenant's to those it named: each gets it as its own.
    def put_deploy_key(change, log)
      names = change.applied? ? change.puts_key_on : []
      return if names.empty?

      steps.follows(change.removes_key? ? :take_key_off : :put_key)
      if change.gives_tenant_key?
        key = SshKey.find_by(kind: "deploy", tenant: change.root, fingerprint: change.plan_facts["puts_key"])
        return log.console("#{change.root}'s deploy key is another by now, so it goes on no other instance.") unless key

        Instance.current.where(tenant: change.root, name: names, deploy_key: nil).find_each { InstanceKey.keep_tenants!(_1, key) }
      end
      steps.following(change.removes_key? ? :take_key_off : :put_key, Runs.put_keys!(tenant: change.root, actor: Audit::SYSTEM, change:, behind: true), root: change.root)
      log.console("#{change.removes_key? ? 'Taking the deploy key off' : 'Adding the deploy key to'} #{names.to_sentence}, in a run of its own.")
    rescue StandardError => e
      log.console("Couldn't start changing the deploy key on #{names.to_sentence} (#{e.class.name.demodulize}): Try again in the instance's Settings starts it.")
    end

    # A key for every instance goes on them, in a run for each tenant.
    def put_personal_key(change, log)
      return unless change.applied? && change.kind == "ssh_key"

      if change.removes_common_key?
        SshKey.removed!(change)
        return ConsoleKeyRotation.settle!(change)
      end
      return ConsoleKeyRotation.settle!(change) if change.rotates_consoles_key?

      SshKey.added_by(change).put!
      SshKey.take_off! # what it took the place of, also where the new one is already
      log.console("Adding the key to the instances, in a run for each tenant.")
    rescue StandardError => e
      log.console("Couldn't start adding the key to the instances (#{e.class.name.demodulize}): the daily run does.")
    end

    # What the volumes run is for, as a step of each kind's change.
    VOLUMES_STEP = { "request" => :check_volumes, "volume_add" => :set_up_volume, "volume_attach" => :set_up_volume, "volume_grow" => :grow_filesystem }.freeze

    # A rebuild (VOLUME-REBUILD) applied: the new VM mounts its volumes at first boot, then the volumes step checks them
    # (and formats only a blank one, as ever). It is always started, volumes or none, as it is the first contact with the
    # new VM, which trusts its new SSH host key (review of #359); with none, it only waits for the instance and cloud-init.
    # Its services are installed again only once it has succeeded (Runs::VolumesJob#services_next), so none starts
    # before its volumes are mounted. A failure to start it is only logged: the run page's Retry starts it again.
    def rebuilt(change, log)
      return unless change.applied?

      steps.follows(:check_volumes)
      started = Runs.mount_volumes!(tenant: change.root, name: change.instance_name, actor: Audit::SYSTEM, change:)
      steps.following(:check_volumes, started, root: change.root, instance: change.instance_name, own: true)
      unless started
        return log.console("Another volumes run is already on its way for #{change.instance_name}, so the rebuild's own, which trusts its new SSH host key and installs its services again, " \
                           "wasn't started: start it with Retry on its Settings tab once that run ends.")
      end

      log.console("Checking #{change.instance_name}'s volumes with Ansible, in a run of its own, which trusts its new SSH host key; its services are installed again once it succeeds.")
    rescue StandardError => e
      log.console("Couldn't start #{change.instance_name}'s volumes run after the rebuild (#{e.class.name.demodulize}); start it with Retry on its Settings tab.")
    end

    # What the request's approval covers of its services (SERVICES-MARKETPLACE): its services file and the ansible/ tree on
    # main at the merge, fingerprinted as a services change's check is (ServicesPlan). Runs::ServiceInstallJob installs
    # only while main's are the same; otherwise a services change, checked and approved, does. nil without services.
    # A rebuild's services are main's file as it is at the apply, which its approval covers as a request's does: the VM's
    # file and tree at the merge (VOLUME-REBUILD). Without a services file, there is nothing to install again.
    def request_services_plan(change, log, workspace)
      file = workspace.join("repo", Generated::ServicesFile.path_for(change.root, change.instance_name))
      return nil unless (change.kind == "request" && change.services_file) || (change.kind == "rebuild" && file.file?)

      ServicesPlan.for(file.file? ? file.read : "", ansible_tree(log, workspace), nil).fingerprint
    end

    # Whether a requested VM boots with cloud-init's grow-root timer, which grows a bigger disk in the guest by itself:
    # whether main's template, which it was created from, has it (review R91-4). Later template changes don't reach it.
    GROW_ROOT_TEMPLATE = "repo/tf-config/modules/cloud-init/templates/cloud-init-userdata.yaml.tftpl".freeze

    # A request's VM grows its disk by itself or not for as long as it exists: recorded on its instance (VM-ONE-SHAPE),
    # which Resize reads, and which TENANT-MOVE carries with the row. An instance row from a VM of the same name retired
    # before is the new VM's now; a new name's row is made by the next plan, which copies it (Runs::InstanceSync).
    # A rebuild's new VM is created from main's template too. So with the console's key it was made with (Runs::ConsoleKey).
    def made_with_on_instance(change)
      return unless %w[request rebuild].include?(change.kind)

      Instance.find_by(tenant: change.root, name: change.instance_name)&.update!(guest_grows_disk: change.guest_grows_disk, console_key: change.console_key, ssh_keys: change.ssh_keys, system_disk: nil)
      made = Instance.current.find_by(tenant: change.root, name: change.instance_name)
      PostgresUse.made!(made, change) if made && change.kind == "request"
    end

    def grows_disk?(change, workspace)
      template = workspace.join(GROW_ROOT_TEMPLATE)
      %w[request rebuild].include?(change.kind) && template.file? && template.read.include?("grow-root.timer")
    end

    # An instance that was off stays off (owner, 2026-12-26; INSTANCE-POWER): Terraform's provider turns on every VM it
    # reconfigures, so once the change is done with it, whatever came of it, a run of its own stops it again. It takes its
    # turn after the runs this started on the instance, on the same key, which need it up. Those an earlier apply of the
    # change found off too. One that can't start now is started within minutes (Runs.start_owed_stops!).
    def left_off(change, log)
      Instance.current.where(stop_owed_for: change.id).order(:name).each do |instance|
        next log.console("#{instance.name} was off before this: it is stopped again once its services are installed.") if change.kind == "rebuild"

        run = Runs.stop_again!(instance)
        log.console("#{instance.name} was off before this: #{run ? 'it is stopped again, in a run of its own' : "something else is looking at its power, so it is stopped again in a few minutes"}.")
      end
    rescue StandardError => e
      log.console("Couldn't start stopping #{@found_off.to_sentence.presence || 'what was off'} again (#{e.class.name.demodulize}): it is tried again in a few minutes.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # Waits, before anything is locked, held or merged, for an earlier apply on the same root or instance to end, then for CI to pass
    # on the approved head, so an approval given while CI runs merges once it passes instead of failing (owner, 2026-12-14),
    # then for its turn on its roots, after any reboot there (take_turn!). Each look is one execution of the job: between two, the run is parked (Runs::Parked) and its job
    # enqueued again, so no worker thread sleeps (review of #253). What it has seen is kept in the run's ci_wait.
    #
    # Nothing is held meanwhile: not the roots' Terraform locks (taken after the merge for the plan and apply, or for a
    # deletion's merge), nor a move's holds (taken by merge_move!, after this). Solid Queue's concurrency limit is let go
    # between looks too, so the order applies on a root were approved in is kept here: a later apply waits for an earlier
    # one still running, parked or not. The approval and its plan are checked as before once CI passes.
    #
    # Fails, unmerged, with the change waiting for approval again, when CI doesn't start or finish in time. A failed or
    # cancelled check, or a merge GitHub still refuses, is merge!'s to refuse. GitHub not answering is tried again until
    # the deadline.
    def await_checks!(change, run, log)
      earlier = earlier_apply(change, run)
      return ci_wait!(run, log, { "state" => "behind", "said" => "Waiting for #{earlier.title}, started earlier, to end first." }) if earlier
      return take_turn!(change, run, log) if change.merged? || change.of_main? # nothing to merge: main has it (SERVICES-CHECK-APPROVE, ADR 0025)

      wait = run.ci_wait.to_h
      since = wait["since"]&.then { Time.zone.parse(_1) } || Time.current
      states, error = begin
        [ github.check_states(change.approved_head_sha, branch: change.branch), nil ]
      rescue Runs::Failure => e
        [ nil, e.message ]
      end
      verdict = states && Integrations::Github.verdict(states)
      return take_turn!(change, run, log) unless verdict.nil? || %i[pending missing].include?(verdict)

      refuse_conflicted!(change) if verdict == :missing # GitHub runs no pull_request workflow on a pull request that conflicts
      waited = Time.current - since
      ci_not_finished!(change, run, states, waited, error) if waited >= (verdict == :missing ? CI_START_WAIT : CI_WAIT)
      ci_wait!(run, log, { "state" => (verdict || :error).to_s, "since" => since.iso8601, "said" => ci_words(change, states, error) })
    end

    # The earliest apply that this one waits for: one on its own concurrency key, or one that applies any root that this one does
    # with Terraform (the network project too, while either has rules to apply there: SERVICE-REACH). Its lock would only refuse this
    # one, after the merge. Two applies never wait for each other: only for one started before.
    def earlier_apply(change, run) = earlier_on_key(change, run) || earlier_on_roots(change, run)

    def earlier_on_roots(change, run)
      roots = terraform_roots(change)
      return if roots.empty?

      others = Run.where(job_type: %w[apply service_apply], id: ...run.id).where("state = 'running' OR (state = 'queued' AND queued_job_id IS NOT NULL)").order(:id)
      others.find { |other| ChangeRequest.find_by(id: other.parameters["change_request"])&.then { terraform_roots(_1).intersect?(roots) } }
    end

    # The roots that an apply plans or applies with Terraform, the network project while it has rules to open. A tenant left out of a
    # Put it back for several is planned again too.
    def terraform_roots(change)
      return change.put_back_wanted if change.puts_back_several?

      [ *turn_roots(change), *(Tenants::Roots::NETWORK if change.opens_reach?) ]
    end

    # The earliest apply started before this one on the same concurrency key, not ended: running (parked or not), or
    # queued with its job (a queued run whose job was never queued is Runs.recover_interrupted!'s). The key is the root's
    # for an apply, and the instance's for a services change (Runs::ServiceProposeJob.ansible_key).
    def earlier_on_key(change, run)
      runs = Run.where(job_type: run.job_type, id: ...run.id).where("state = 'running' OR (state = 'queued' AND queued_job_id IS NOT NULL)").order(:id)
      return runs.where(root: run.root).first unless run.job_type == "service_apply"

      runs.find { ChangeRequest.find_by(id: _1.parameters["change_request"])&.instance_name == change.instance_name }
    end

    # Parks the run until the next look, saying what it waits for when that changed: in the log and the run's summary,
    # and live on the run's page and its change's (Run#broadcast_state).
    def ci_wait!(run, log, wait)
      said = wait["said"]
      unless run.ci_wait.to_h["said"] == said
        log.console(said)
        run.update_columns(summary: said)
        run.broadcast_state
      end
      run.update_columns(ci_wait: wait)
      raise Runs::Parked, CI_POLL
    end

    # What it waits for now: each required workflow that hasn't passed, or why GitHub couldn't be read.
    def ci_words(change, states, error)
      return "Couldn't read CI on pull request ##{change.pr_number} (#{error}): trying again." if error

      waiting = states.reject { |_, state| state == :passed }.map { |name, state| "#{name} #{state == :missing ? 'not started yet' : 'running'}" }
      "Waiting for CI on pull request ##{change.pr_number}: #{waiting.to_sentence}."
    end

    def ci_waited(run)
      return if run.ci_wait.nil?

      run.update_columns(summary: (run.summary == run.ci_wait["said"] ? nil : run.summary), ci_wait: nil)
      run.broadcast_state
    end

    # The wait for CI ends (passed, or failed, for merge! to say), and the apply takes its turn on its roots under their
    # lock (Runs::RootTurn, INSTANCE-REBOOT): before its merge, or before its first plan when it is merged already. From
    # then on (runs.turn_roots) no instance in them is rebooted until this run ends. While a reboot is there first, it
    # parks and looks again, as for CI: an instance that is booting can fail this apply or show as drift. A rename waits the
    # same for a switch of maintenance on the instance or a tunnel of its (INSTANCE-MAINTENANCE), which waits for it from
    # then on (Runs::MaintenanceJob). A change of an instance waits the same for a restart of its containers (DockerRequest), and
    # for a move of its service data, which waits for it too (DataMoveHold).
    def take_turn!(change, run, log)
      roots = turn_roots(change)
      first = Run.transaction do
        Runs::RootTurn.take(change.moves_data? ? [ change.root ] : roots)
        first = DataMoveHold.at_work(change) || Reboot.on(roots).first || (Maintenance.switches_of(change).first if change.kind == "rename") || DockerRequest.at_work(change)
        next first if first

        raise Runs::Ended if Run.where(id: run.id, state: "running").update_all(turn_roots: roots.presence).zero?

        change.note_data_move!(turn: run.id) if change.moves_data?
        nil
      end
      case first
      when nil then ci_waited(run)
      when ChangeRequest then ci_wait!(run, log, { "state" => "runs", "said" => "Waiting for change ##{first.id} on #{(change.puts_back? ? first : change).instance_name} to end first." })
      when MaintenanceSwitch then ci_wait!(run, log, { "state" => "switch", "said" => "Waiting for #{first.app}'s maintenance to be turned #{first.turn} first." })
      when ->(run) { DockerRequest::JOBS.include?(run.job_type) }
        ci_wait!(run, log, { "state" => "docker", "said" => "Waiting for the #{first.job_type == 'docker_prune' ? 'image clean-up' : 'container restart'} on #{first.parameters['instance']} to end first." })
      else ci_wait!(run, log, { "state" => "reboot", "said" => "Waiting for #{first.parameters['instance']}'s #{Reboot.noun(first)} to end first." })
      end
    end

    # The roots the run applies with Terraform: none for a services change without a tunnel, which the instance's ansible
    # key keeps apart from its reboot. A rename's tunnels' too, whose instances it signs in to (INSTANCE-RENAME).
    def turn_roots(change)
      return change.held_roots if change.kind == "rename"

      change.kind == "services" && !change.tunnel? ? [] : change.roots
    end

    def ci_not_finished!(change, run, states, waited, error)
      ci_waited(run)
      minutes = (waited / 60).floor
      number = "pull request ##{change.pr_number}"
      if error
        refuse_unmerged!(change, "CI on #{number} couldn't be read for #{minutes} minutes (#{error}): nothing was merged. " \
                                 "The change waits for your approval again: approve again once GitHub answers.")
      end
      if states.values.all?(:missing)
        refuse_unmerged!(change, "CI hasn't started on #{number} after #{minutes} minutes: nothing was merged. The change waits for your approval again: " \
                                 "check in GitHub that #{states.keys.to_sentence} run on it, then approve again once they have passed.")
      end
      waiting = states.reject { |_, state| state == :passed }.keys
      refuse_unmerged!(change, "#{waiting.to_sentence} #{waiting.one? ? "hasn't" : "haven't"} finished on #{number} after #{minutes} minutes: nothing was merged. " \
                               "The change waits for your approval again: approve again once #{waiting.one? ? 'it has' : 'they have'} passed.")
    end

    # Merges the approved head, once CI passed on it (await_checks! waited for that). Returns the merge commit.
    def merge!(change, log)
      checks = github.checks(change.approved_head_sha, branch: change.branch)
      refuse_checks!(change, checks) unless checks == :passed
      @merge_asked = true # from here on, the merge may have happened (Runs::MoveWork#merge_move!)
      merge = begin
        github.merge(change.pr_number, sha: change.approved_head_sha, title: "#{change.title} (change ##{change.id})")
      rescue Integrations::Github::HeadMoved
        raise
      rescue Integrations::Github::MergeRefused => e
        merge_refused(change, e)
      rescue Runs::Failure
        # The answer was lost, or it was merged already: what GitHub says the pull request is decides (review R88-2).
        github.merged_commit(change.pr_number, head: change.approved_head_sha) || raise
      end
      change.merged!(merge)
      log.console("Merged pull request ##{change.pr_number} as #{merge[0, 7]}.")
      merge
    end

    # The instances as they are now. The apply already succeeded, so a failure here is only logged (review R88-8).
    def refresh(change, log)
      Runs.refresh_plans!(roots: %w[access_control access_list].include?(change.kind) || change.puts_back_several? ? change.roots : [ change.root, *change.source_root ], actor: Audit::SYSTEM)
    rescue StandardError => e
      log.console("Couldn't start a plan to refresh the instances (#{e.class.name.demodulize}); Refresh on Instances starts one.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # A retire's host in Fleet Security, now that the VM is gone (ADR 0015): its own run, so Fleet Security being down or refusing
    # never touches the applied change. A failure to start it is only logged; the change's page offers it again.
    def retire_fleet_host(change, run, log)
      return unless change.kind == "retire"

      log.console("Retiring #{change.instance_name}'s host in Fleet Security in a run of its own.") if change.retire_fleet_host!(actor: run.starter)
    rescue StandardError => e
      log.console("Couldn't start retiring the host in Fleet Security (#{e.class.name.demodulize}); the change's page offers it again.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # GitHub's definite no to the merge, as for a required check still running. Unmerged, the change waits for approval
    # again. Merged at the approved head after all (an earlier answer lost), the apply goes on. Merged at another head,
    # the change fails for Plan again to settle, never waiting as if nothing were on main (review of #253).
    def merge_refused(change, error)
      head = github.merged_head(change.pr_number)
      return github.merged_commit(change.pr_number, head: change.approved_head_sha) if head == change.approved_head_sha
      raise Runs::Failure.new("error", "pull request ##{change.pr_number} was merged at #{head.first(7)}, not the approved head: Plan again settles it") if head

      refuse_conflicted!(change)
      refuse_unmerged!(change, "#{error.message}: nothing was merged. The change waits for your approval again: approve again once its required checks have passed.")
    end

    # A pull request that conflicts with main can never merge (CHANGE-PR-CLEANUP): rather than wait for an approval that
    # can't help, the change fails for good (Runs::Final), and a worker run closes its pull request. A new change of the
    # file, made from main as it is now, takes its place.
    def refuse_conflicted!(change)
      conflicted = begin
        github.pull_conflicted?(change.pr_number)
      rescue Runs::Failure
        false # unread: the wait, or the refusal, goes on as before
      end
      return unless conflicted

      raise Runs::Final.new("refused", "pull request ##{change.pr_number} conflicts with main, which changed since it was opened, so it can never merge: " \
                                       "nothing was merged. The console closes it; make the change again.")
    end

    # Why the checks stop the merge: one failed or was cancelled, or (a re-run since the wait) one runs again.
    def refuse_checks!(change, checks)
      number = "pull request ##{change.pr_number}"
      if checks.is_a?(Symbol) # pending or missing
        refuse_unmerged!(change, "CI hasn't passed on #{number} yet: nothing was merged. The change waits for your approval again: approve again once it has passed.")
      end
      names = checks[1].first(3)
      if checks[2] == :cancelled
        refuse_unmerged!(change, "#{names.to_sentence} #{names.one? ? 'was' : 'were'} cancelled on #{number}: nothing was merged. " \
                                 "Re-run #{names.one? ? 'it' : 'them'} in GitHub, then approve the change again once #{names.one? ? 'it has' : 'they have'} passed.")
      end
      refuse_unmerged!(change, "#{names.to_sentence} failed on #{number}: nothing was merged. #{names.one? ? 'Its log' : 'Their logs'} on GitHub say#{'s' if names.one?} why. " \
                               "The change waits for your approval again: re-run #{names.one? ? 'it' : 'them'} in GitHub if it was a flake and approve again " \
                               "once #{names.one? ? 'it passes' : 'they pass'}, or reject the change.")
    end

    # The last look at a request's names before its merge, which may be days after its pull request opened: another's by
    # now, or with a record in Cloudflare. The change waits again, and so when Cloudflare can't be asked.
    def refuse_taken_names!(change, log)
      return if change.merged?

      taken = HostnameUse.refusal(change)
      refuse_unmerged!(change, "#{taken}: nothing was merged. Reject this change, then ask for it with another name") if taken
      why = begin
        refuse_recorded_name!(change, log, nothing: "nothing was merged", again: "approve it again")
        nil
      rescue Runs::Failure => e
        e.message
      end
      refuse_unmerged!(change, why) if why
    end

    # Before the merge, as with every plan (ChangeRequestWork#takeover_moved_by): the change waits again.
    def refuse_unfinished_takeover_unmerged!(change, run, log)
      return if change.merged? || change.unfinished_takeovers.empty?

      before_merge(change, run, log) do |workspace|
        why = begin
          takeover_moved_by(change.unfinished_takeovers.map(&:root).uniq.index_with { main_plan(log, workspace, _1) }, change)
        rescue Runs::Failure => e
          raise unless e.reason == "exit_status" # as when the record its import names is gone

          change.unfinished_takeover_refusal
        end
        refuse_unmerged!(change, "#{why}. Nothing was merged") if why
      end
    end

    # A look at main as it is now, for an unmerged change: when it can't be had, the change waits again.
    def before_merge(change, run, log)
      in_workspace(run) do |workspace|
        clone(log, workspace)
        yield workspace
      end
    rescue Runs::Failure => e
      raise if e.reason == "interrupted" || change.waiting_for_approval?

      refuse_unmerged!(change, "main couldn't be planned (#{e.message.delete_suffix('.')}): nothing was merged. Wait a moment, then approve it again")
    end

    # The approval stands for nothing unmerged: the change waits again with the same plan, saying why on its page (and on
    # this run's), so the owner knows what to wait for before approving again.
    def refuse_unmerged!(change, message)
      change.update!(state: "waiting_for_approval", approved_plan_hash: nil, approved_head_sha: nil, approved_base_sha: nil, approved_by_label: nil, approved_at: nil,
                     failure: masked(message.to_s).first(1000))
      raise Runs::Failure.new("refused", message)
    end

    # Why the plan of main needs a new approval, or nil. One that goes on though main had moved is recorded so.
    def asks_again(change, plan, merged_now, main, log, workspace)
      moved = moved(change, merged_now, main, log, workspace)
      stands = moved && still_approved?(change, plan, main, log, workspace)
      reason = unapproved(change, plan, moved && !stands)
      goes_on_moved!(change, main, log) if stands && reason.nil?
      reason
    end

    # Whether main moved after the approved plan (FR-S.2). Just merged: main must be the merge commit, and the commit under
    # it on main the one the plan was made on. Merged before (a new plan approved since): main must be that plan's commit.
    def moved(change, merged_now, main, log, workspace)
      return main != change.approved_head_sha unless merged_now
      return true unless main == merged_now

      rev_parse(log, workspace, "#{merged_now}^1") != change.approved_base_sha
    end
  end
end
