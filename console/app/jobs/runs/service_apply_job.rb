module Runs
  # Applies an approved services change (P4-INSTALL, FR-4.2, FR-S.2; ADR 0009): merges its pull request once Infra CI
  # passed on the approved head (ApplyJob#merge!), then runs Ansible from main against the instance, but only if main's
  # services file and ansible/ tree are the ones approved (ServicesPlan). Otherwise a new approval is needed and nothing
  # is applied. Afterwards a plan of its tenant's root records the new services, and a check shows where the instance stands.
  # Check and approve's change (SERVICES-CHECK-APPROVE) has no pull request: nothing is merged, and main is applied the same way.
  #
  # The fleet agent (FLEET-AGENT-SERVICE): when main's file lists it, the worker gets its one-time token from fleet-cmdb
  # first (Runs::FleetEnrollment). A change that removes it plays fleet_agent_remove.yml before the services, which really
  # uninstalls it, and as soon as that has finished retires its host in fleet-cmdb in a fleet_retire run of its own,
  # whatever the rest of the apply does.
  #
  # Cloudflare Tunnel (CLOUDFLARE-TUNNEL-SERVICE, Runs::TunnelWork): a change that writes or deletes its tunnel file binds
  # its approval to the root's plan too, and applies Terraform, then Ansible, with the tunnel's credential in the
  # play's environment; its Remove stops cloudflared first, then Terraform destroys the tunnel. Any other change's apply on
  # an instance with the tunnel passes the credential too (Runs::TunnelCredential), so one that lost it gets it back.
  #
  # One that puts an app online (ONLINE-ONE-CHANGE, ChangeOnline) binds and applies its rules, then the app's sign-in (Runs::SignInWork),
  # then the tunnel's part as any.
  #
  # The GitHub runner (RUNNER-REGISTRATION-SCOPE, Runs::RunnerRegistration): a change of the runner (or Check and
  # approve's apply) gets a registration token for each of its runners and, best effort, removal tokens for the target
  # being replaced, minted with the GitHub App before any play runs; its Remove plays github_runner_remove.yml first,
  # which deregisters every runner after its job. Once the role has run, finished or not, any runner of the install's
  # names left on a target it no longer belongs to is deleted.
  class ServiceApplyJob < ApplyJob
    include AnsibleWork
    include FleetEnrollment
    include TunnelWork
    include TunnelCredential
    include RunnerRegistration
    include DataMove
    include OriginWork

    job_type "service_apply"
    NEEDED = %w[github_app vm_access].freeze
    # The fleet agent role's report that it found an agent enrolled already (Runs::FleetEnrollment#drop_unused_host).
    READS_REPORTS = true
    parameter :tenant, :tenant
    parameter :change_request, :change_request, state: %w[applying]
    validate_parameters { |values| { "change_request" => "is for another tenant" } unless ChangeRequest.find(values["change_request"]).root == values["tenant"] }
    limits_concurrency to: 1, key: ->(run_id) { Runs::ServiceProposeJob.ansible_key(run_id) }, duration: 16.hours # longer than its commands' timeouts together

    def secrets_for(run) = failing_change(change_request(run), from: CHANGE_STATE) { reach_secrets(change_request(run), super.merge(fleet_secrets, tunnel_secrets(change_request(run).root, change_request(run).instance_name), cloudflare_secrets(change_request(run).root, change_request(run).instance_name))) }

    # Its containers could take a volume that is being detached (VOLUME-DELETE-ATTACHED).
    def refuse_detaching!(change)
      detach = Runs::DetachBlock.on_instance(change.root, change.instance_name) or return
      raise Runs::Failure.new("refused", "#{detach.detach_first}") if change.merged? || change.checks_main?

      refuse_unmerged!(change, "#{detach.detach_first}; nothing was merged")
    end

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        steps.start(:final_checks)
        refuse_console_restart!(change, change.files.first.dig("services", "services").to_h)
        refuse_held!(change) if change.opens_reach?
        await_checks!(change, run, log)
        refuse_held!(change) if change.opens_reach? # again: a move may have taken the network project meanwhile
        refuse_detaching!(change)
        refuse_taken_names!(change, log) unless change.checks_main?
        recheck_records!(change, run, log)
        recheck_reach!(change, log)
        refuse_leftovers!(change, run, log) if change.takes_over.any?
        refuse_unfinished_takeover_unmerged!(change, run, log) if change.tunnel? && change.leaves_records.none? { |_, was| was.key?("from") }
        recheck_origins_unmerged!(change, run, log)
        copy_data!(change, run, log) if change.moves_data?
        with_first_copy(change, run, log) { merge!(change, log) } unless change.merged? || change.checks_main?
        in_workspace(run) do |workspace|
          main = clone(log, workspace)
          run.update_columns(commit_sha: main)
          file = workspace.join("repo", change.target_path)
          content = file.file? ? file.read : ""
          refuse_console_restart!(change, YAML.safe_load(content) || {})
          refuse_off_main!(change, workspace, content)
          tree = ansible_tree(log, workspace)
          host = ansible_host(log, workspace, change.root, change.instance_name)
          @nothing_listed = nothing_listed?(content)
          env = secret_env(log)
          rules = on_main { reach_plan(change, log, workspace, lock: true) }
          sign_in = on_main { sign_in_plan(change, log, workspace, lock: true) }
          terraform = on_main { tunnel_terraform(change, log, workspace, lock: true) } if change.tunnel?
          services = ServicesPlan.for(content, tree, nil)
          bound = lambda do |own|
            own = BoundPlan.for(sign_in, own, name: "Sign-in") if sign_in
            rules ? BoundPlan.for(rules, own) : own
          end
          unless bound.(terraform ? TunnelPlan.for(services, terraform) : services).approved_as?(change.approved_plan_hash)
            # Checked again first, so what waits for approval is a check of main as it is now.
            drop_first_copy(change, log, workspace, host) if change.moves_data?
            recap = change.moves_data? ? check_move!(change, log, workspace, host) : playbook(log, workspace, host, env, check: true)
            refuse_unreached!(change.instance_name)
            recheck = check_summary(recap)
            services = ServicesPlan.for(content, tree, "Main changed since the approved check. #{recheck}")
            plan = terraform ? TunnelPlan.for(services, terraform, summary: "Main changed since the approved check. Terraform: #{terraform.summary} #{recheck}") : services
            plan = bound.(plan)
            run.update_columns(summary: plan.summary)
            waits_for_approval!(change, run, plan, head_sha: main, base_sha: nil, workspace:, terraform: with_sign_in(change, terraform, sign_in), services: services_facts(change, workspace, nil, [ recap ]))
            raise Runs::Failure.new("needs_approval", "main's services file#{', rules' if rules}#{', sign-in' if sign_in}#{', Terraform plan' if terraform} or Ansible roles aren't the ones approved: nothing was applied, and a new check waits for approval")
          end

          refuse_unsigned_routes!(workspace, content, change)
          open_reach!(change, log) # first: what is installed needs them
          expose_port!(change, log)
          set_up_sign_in!(change, sign_in, log) # before its hostname
          terraform = planned_after_sign_in(change, terraform, log, workspace)

          # Before any play too: a tunnel change's own is read once its Terraform is applied, below.
          env = env.merge(tunnel_env(log, workspace, change.root, change.instance_name, content)) unless terraform
          # The runner's tokens first, before any play that removes something: a Remove's deregistration needs them.
          runner = runner_inputs(content)
          env = env.merge(runner_env(log, change, runner))
          begin
            remove_agent!(log, workspace, host, env, change, run) if change.removes_agent?
            if change.removes_tunnel?
              remove_tunnel!(log, workspace, host, env, change)
              Instance.current.find_by(tenant: change.root, name: change.instance_name)&.then { Maintenance.tunnel_gone!(_1) } # its page is gone too
            end
            @runner_next = true
            remove_runner!(log, workspace, host, env, change) if change.removes_runner?
            taking = change.takes_over.any?
            unless change.moves_data?
              steps.start(terraform && !taking ? (change.removes_tunnel? ? :delete_tunnel : :update_tunnel) : :update_services) # the one that it stops
              recheck_origins!(change, log, workspace, host, content)
            end
            move_records!(change, log, workspace) if terraform && !taking
            change.moves_data? ? move_data!(change, log, workspace, host) : steps.start(:update_services)
            env = env.merge(tunnel_credential(log, workspace, change.root, change.instance_name)) if change.tunnel_values
            after = run.log_lines.maximum(:position) || 0
            recap = playbook(log, workspace, host, env.merge(fleet_env(log, change.root, change.instance_name, content)), check: false, tags: (MOVED_TAGS if change.moves_data?), extra_vars: role_told(change, content))
            drop_unused_host(run, log, change.root, change.instance_name)
            unless recap&.finished?
              refuse_unreached!(change.instance_name)
              refuse_reported_origins!(change, run, content, after:)
              raise Runs::Failure.new("exit_status", "Ansible didn't finish on #{change.instance_name} (#{recap ? "#{recap.unreachable} unreachable, #{recap.failed} failed" : 'no recap'})")
            end
            note_held!(change, change.instance_name, https_routes(content), log, after:) if only_removes_routes?(change, content)
            # The hostnames are served here by now, so their records can move (TUNNEL-ROUTE-TAKEOVER).
            refuse_unready_tunnel!(change, log, workspace, host) if taking
            move_records!(change, log, workspace) if taking && terraform
          ensure
            # Once the role has run, whether or not it finished: no runner is left registered where it no longer belongs.
            # Not when no play of it got into the instance, whose runners are as they were.
            sweep_runners(log, change.instance_name, runner, change.runner_before) if @runner_played
          end

          change.update!(state: "applied")
          ChangeRequest.settle_renames!(tunnel: [ change.root, change.instance_name ]) # its routes were applied with it
          steps.done
          @content = content
          read_liveness(log, change.root, change.instance_name) if listed?(content)
          run.update_columns(summary: "Applied: #{recap.changed} tasks changed.")
          log.console("Applied #{main[0, 7]} to #{change.instance_name}: #{recap.changed} tasks changed.")
        end
      end
      follow_up(change, log)
    end

    private

    # The tunnel's part in Terraform. The records it takes over or lets go are looked at once more, as nothing else says that
    # one changed since it was planned.
    def move_records!(change, log, workspace)
      refuse_changed_takeovers!(change, nothing: "no DNS record was moved")
      look_at_leaving!(change, nothing: "no DNS record was changed")
      steps.start(change.removes_tunnel? ? :delete_tunnel : :update_tunnel)
      apply_tunnel(change, log, workspace)
    end

    # The last look at a tunnel's new routes in Cloudflare before the merge, against main as it is now. The change waits
    # again when one has a record by now, and so when Cloudflare can't be asked. Merged already, only the records it takes
    # over, before Terraform's plan, which only fails when one is gone.
    def recheck_records!(change, run, log)
      return refuse_changed_takeovers!(change, nothing: "no DNS record was moved") if change.merged?
      return if change.tunnel_values.nil? || (change.tunnel_values["routes"].blank? && change.leaves_records.empty?)

      in_workspace(run) do |workspace|
        clone_before_merge(log, workspace)
        recheck_new_records!(change, workspace, log)
      end
    rescue TunnelTakeover::Changed
      raise # its page says what isn't so any more: it is planned again
    rescue Runs::Failure => e
      raise if e.reason == "interrupted" # the worker is stopping

      refuse_unmerged!(change, e.message)
    end

    def clone_before_merge(log, workspace)
      clone(log, workspace)
    rescue Runs::Failure => e
      raise if e.reason == "interrupted"

      raise Runs::Failure.new(e.reason, "main couldn't be read (#{e.message}): nothing was merged. Wait a moment, then approve it again")
    end

    # Every play but a check, a removal's too, recorded before it starts (ApplyJob#terraform_apply). Taken back when it was
    # the first thing done and never got into the instance: no task ran there (Runs::Reach). @runner_played likewise, so a
    # play that raises (stopped at the time limit) is still swept after.
    # Nor a move's first copy, which leaves everything as it was (Runs::DataMove).
    def playbook(*, check:, **)
      return super if check || @only_copies

      change = change_request(@run)
      first = change.touched_at.nil?
      change.touched!
      played = @runner_played
      @runner_played = true if @runner_next
      super.tap do |recap|
        never_in = @reach_problem.present? && recap.present? && recap.ok.zero? && recap.changed.zero?
        @runner_played = played if never_in
        change.never_touched! if first && never_in
      end
    end

    # A write to fleet-cmdb (Runs::FleetEnrollment), recorded before it is made, and taken back when fleet-cmdb
    # refused it. An error of its own, or no answer, leaves it: the write may have been made.
    def writing_to_fleet
      change = change_request(@run)
      first = change.touched_at.nil?
      change.touched!
      yield
    rescue Integrations::FleetCmdb::Refused => e
      change.never_touched! if first && e.status < 500
      raise
    end

    # Remove really uninstalls the fleet agent (FLEET-AGENT-SERVICE): its uninstall play, before the services; once it
    # has finished, the host is retired, whatever the rest of the apply does (the agent is gone either way).
    def remove_agent!(log, workspace, host, env, change, run)
      steps.start(:uninstall_agent)
      recap = playbook(log, workspace, host, env, check: false, file: "fleet_agent_remove.yml")
      return retire_removed_agent(change, run, log) if recap&.finished?

      refuse_unreached!(change.instance_name)
      raise Runs::Failure.new("exit_status", "Ansible didn't uninstall the fleet agent from #{change.instance_name} " \
                                             "(#{recap ? "#{recap.unreachable} unreachable, #{recap.failed} failed" : 'no recap'}): nothing else was applied")
    end

    # Remove deregisters every runner (RUNNER-REGISTRATION-SCOPE), each after its job, before the services; nothing else
    # is applied when it doesn't finish.
    def remove_runner!(log, workspace, host, env, change)
      steps.start(:remove_runner)
      recap = playbook(log, workspace, host, env, check: false, file: "github_runner_remove.yml")
      return if recap&.finished?

      refuse_unreached!(change.instance_name)
      raise Runs::Failure.new("exit_status", "Ansible didn't remove the GitHub runner from #{change.instance_name} " \
                                             "(#{recap ? "#{recap.unreachable} unreachable, #{recap.failed} failed" : 'no recap'}): nothing else was applied")
    end

    # Remove stops cloudflared before Terraform destroys its tunnel (CLOUDFLARE-TUNNEL-SERVICE): a tunnel destroyed under a
    # running connector would leave it retrying. Nothing else is applied when it doesn't finish.
    def remove_tunnel!(log, workspace, host, env, change)
      steps.start(:stop_tunnel)
      recap = playbook(log, workspace, host, env, check: false, file: "cloudflare_tunnel_remove.yml")
      return if recap&.finished?

      refuse_unreached!(change.instance_name)
      raise Runs::Failure.new("exit_status", "Ansible didn't stop cloudflared on #{change.instance_name} " \
                                             "(#{recap ? "#{recap.unreachable} unreachable, #{recap.failed} failed" : 'no recap'}): nothing else was applied, and the tunnel is still there")
    end

    # Once the agent is uninstalled, its host in fleet-cmdb: retired by the id the instance stored, in a run of its own,
    # started at once, so fleet-cmdb being down never undoes the apply and a later failure of the services never leaves
    # the host enrolled; the change's page offers it again. A host the console didn't pre-register isn't retired: the
    # change says to retire it by hand.
    def retire_removed_agent(change, run, log)
      id = Instance.current.find_by(tenant: change.root, name: change.instance_name)&.fleet_host_id
      unless id
        note = "The console didn't pre-register #{change.instance_name}'s host in fleet-cmdb, so it doesn't retire it: retire it there by hand."
        change.update!(fleet_state: "by_hand", fleet_note: note)
        return log.console(note)
      end

      change.update!(fleet_host_id: id)
      log.console("Retiring #{change.instance_name}'s host in fleet-cmdb (##{id}) in a run of its own.") if change.retire_fleet_host!(actor: run.starter)
    rescue StandardError => e
      # Its own write, outside the transaction that rolled back: the change's page then shows the host and offers to
      # retire it again, and a reinstall waits for that (review of #313).
      note = "Couldn't start retiring the host in fleet-cmdb (#{e.class.name.demodulize}); the change's page offers it again."
      ChangeRequest.where(id: change.id, fleet_state: nil).update_all(fleet_state: "retire_failed", fleet_note: note, updated_at: Time.current)
      log.console(note)
    end

    # The root's plan records the new services; a check then shows the instance in sync. Neither can undo the apply,
    # so a failure to start them is only logged. With no service left there is nothing to check.
    def follow_up(change, log)
      Runs.refresh_plans!(roots: change.roots, actor: Audit::SYSTEM)
      Runs.check_services!(tenant: change.root, name: change.instance_name, actor: Audit::SYSTEM) unless @nothing_listed
      read_tunnel_next(change.root, change.instance_name, @content)
    rescue StandardError => e
      log.console("Couldn't start the plan and check that follow an apply (#{e.class.name.demodulize}); Refresh on Instances, and Check now, start them.")
    end
  end
end
