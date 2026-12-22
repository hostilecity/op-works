module Runs
  # A rename's run (INSTANCE-RENAME, "The order, and what is true if it stops"), inside the apply job: one approval of every
  # plan, then its steps, each recorded on the change (rename_step) once done, so a run that stops is tried again from the
  # first one not done.
  #
  # Before the merge, nothing is changed: CI has passed, the console gets into the instance with sudo at its own address,
  # what names it hasn't changed since the approval, and Cloudflare still has no record of the new DNS name. The merge
  # takes the holds (RootHold) in its transaction, as a move's does (MoveWork#merge_move!). Then the merged commit is
  # planned, checked (Runs::RenameCheck) and applied only if it is the plan approved.
  #
  # 1. renamed: its tenant's root applied, which renames the VM and its DNS record; then, in one transaction, the
  #    console's own records (Instance.rename_records!); then its SSH host key moves to the new name.
  # 2. rules_updated: the network project's, when rules name it.
  # 3. hostnames_moved: the tunnel role on each tunnel that routes to it, when its DNS name changed. Nothing is left on any
  #    of the roots then, so the holds go.
  # 4. done: its own hostname, when its name changed.
  #
  # One that stops in 1 or 2 is planned again, and asks for a new approval of what is left (Plan again). In 3 and 4 there is
  # nothing left to plan: Try again (RenameChange#retry_rename!) runs them again without one. Every step does nothing that is
  # done already.
  module RenameWork
    extend ActiveSupport::Concern
    include RenameFiles

    private

    def execute_rename(change, run, log)
      rename_run(change, run, log)
    ensure
      next_step(log, "Couldn't start a plan to refresh the instances (%s); Refresh on Instances starts one.") { Runs.refresh_plans!(roots: [ change.root ], actor: Audit::SYSTEM) if change.reload.merged? }
    end

    def rename_run(change, run, log)
      retried = run.parameters["resume"].present?
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        steps.start(:final_checks)
        rename_blocked!(change)
        await_checks!(change, run, log)
        ready_to_rename!(change, run, log) unless change.merged?
        merged_now = merge_move!(change, log) unless change.merged?
        in_workspace(run) do |workspace|
          main = clone(log, workspace, depth: self.class::HISTORY)
          run.update_columns(commit_sha: main)
          plans = retried ? {} : approved_plans(change, run, log, workspace, main, merged_now).then { _1.respond_to?(:plans) ? _1.plans : { change.root => _1 } }
          rename_steps(change, log, workspace, plans)
          steps.done
        end
        log.console(change.name_changes? ? "#{change.renamed_from} is #{change.instance_name} everywhere." : "#{change.instance_name}'s DNS name is #{change.dns_to}.")
      end
    end

    # At once, so an approval that can't be used isn't waited for: checked again under the lock at the merge.
    def rename_blocked!(change)
      reason = change.rename_refusal or return
      refuse_unmerged!(change, "#{reason.delete_suffix('.')}: nothing was merged")
    end

    # The last look before the merge, from main as it is. Whatever stops it, nothing was merged and the change waits again.
    def ready_to_rename!(change, run, log)
      in_workspace(run) do |workspace|
        clone(log, workspace)
        refuse_unlisted!(change, workspace.join("repo"))
        refuse_taken_dns_name!(change, log, nothing: "nothing was merged")
        host, problem = rename_ansible.reach(change, log, workspace)
        raise Runs::Failure.new("refused", problem) if problem

        change.update!(rename_facts: change.rename_facts.merge("host" => host))
      end
    rescue Runs::Failure => e
      refuse_unmerged!(change, "#{e.message.delete_suffix('.')}. Nothing was merged, and the change waits for your approval again")
    end

    def rename_ansible = (@rename_ansible ||= RenameAnsible.new(run: @run, integrations: @integrations, credentials: @credentials, ssh_user: @ssh_user))

    # Whether a step isn't done yet.
    def rename_left?(change, step) = change.rename_step.nil? || RenameChange::RENAME_STEPS.index(change.rename_step) < RenameChange::RENAME_STEPS.index(step)

    def rename_steps(change, log, workspace, plans)
      rename_instance(change, log, workspace, plans)
      update_rules(change, log) if rename_left?(change, "rules_updated")
      move_hostnames(change, log, workspace) if rename_left?(change, "hostnames_moved")
      change_hostname(change, log, workspace)
    end

    # Step 1. A plan tried again with nothing left in this root isn't applied again.
    def rename_instance(change, log, workspace, plans)
      left = rename_left?(change, "renamed")
      if left || (plans[change.root] && plans[change.root].summary != "No changes.")
        steps.start(:rename_instance)
        apply_root(change.root, log)
      end
      if left
        ChangeRequest.transaction do
          Instance.rename_records!(change)
          change.update!(rename_step: "renamed")
        end
        log.console("#{change.renamed_from} is #{change.instance_name} in the console, with its history.") if change.name_changes?
      end
      rename_ansible.move_host_key(log, workspace, change.rename_facts.fetch("host"), rename_ansible.host(log, workspace, change.root, change.instance_name)) if change.dns_changes?
    end

    def apply_root(key, log)
      Runs::TerraformLock.hold(key) do
        dir = @root_workspaces.fetch(key)
        terraform_apply(log, dir, root_dir(dir, key))
      end
      log.console("Applied #{Tenants::Roots.path(key)}.")
    end

    # Step 2.
    def update_rules(change, log)
      if change.renames_rules?
        steps.start(:rename_rules)
        apply_root(Tenants::Roots::NETWORK, log)
      end
      change.update!(rename_step: "rules_updated")
    end

    # Step 3. A tunnel's configuration names the DNS name alone, so nothing changes in it when only the name did.
    def move_hostnames(change, log, workspace)
      if change.dns_changes? && change.rename_tunnels.any?
        steps.start(:rename_hostnames)
        change.rename_tunnels.each do |tenant, name|
          name = change.instance_name if tenant == change.root && name == change.renamed_from
          rename_ansible.update_tunnel(change, log, workspace, tenant, name)
          log.console("#{name} now reaches #{change.dns_to}.")
        end
      end
      ChangeRequest.transaction do
        RootHold.release!(change)
        change.update!(rename_step: "hostnames_moved")
      end
    end

    # Step 4, and the end.
    def change_hostname(change, log, workspace)
      if change.name_changes?
        steps.start(:rename_hostname)
        rename_ansible.change_hostname(change, log, workspace)
        log.console("The hostname is #{change.instance_name}, and stays #{change.instance_name} after a restart.")
      end
      change.update!(state: "applied", rename_step: "done")
    end
  end
end
