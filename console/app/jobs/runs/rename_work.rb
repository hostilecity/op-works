module Runs
  # A rename's run (INSTANCE-RENAME, "The order, and what is true if it stops"), inside the apply job: one approval of every
  # plan, then its steps, each recorded on the change (rename_step) once done, so a run that stops is tried again from the
  # first one not done.
  #
  # Before the merge, nothing is changed: CI has passed, the console gets into the instance with sudo at its own address, by
  # the SSH host key it has pinned, the tunnel role passes its check on each tunnel, what names it hasn't changed since the
  # approval, Cloudflare still has no record of the new DNS name, and the pull request merged with main as it is now plans
  # nothing but the rename. The merge takes the holds (RootHold) in its transaction, as a move's does
  # (MoveWork#merge_move!); a pull request merged by hand on GitHub is taken as merged, and held the same. Then the merged
  # commit is planned, checked (Runs::RenameCheck) and applied only if it is the plan approved.
  #
  # 1. renamed: its tenant's root applied, which renames the VM and its DNS record; then, in one transaction, the
  #    console's own records (Instance.rename_records!).
  # 2. rules_updated: the network project's, when rules name it. All there was to plan is done, so from here the rename ends
  #    applied, whatever happens: what is left is recorded with it (RenameChange#rename_left).
  # 3. hostnames_moved: the tunnel role on each tunnel that routes to it, when its DNS name changed. Then the holds go.
  # 4. done: its own hostname, when its name changed.
  #
  # One that stops in 1 or 2 is planned again, and asks for a new approval of what is left (Plan again). One of 3 or 4 that
  # doesn't work doesn't stop the others, and is tried again by itself (RenameChange#retry_rename!).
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
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        steps.start(:final_checks)
        merged_now = merged_by_hand!(change, log) unless change.merged?
        rename_blocked!(change) unless change.merged?
        await_checks!(change, run, log)
        ready_to_rename!(change, run, log) unless change.merged?
        merged_now ||= merge_move!(change, log) unless change.merged?
        hold_merged!(change)
        in_workspace(run) do |workspace|
          main = clone(log, workspace, depth: self.class::HISTORY)
          run.update_columns(commit_sha: main)
          plans = change.rename_applied? ? {} : approved_plans(change, run, log, workspace, main, merged_now).then { _1.respond_to?(:plans) ? _1.plans : { change.root => _1 } }
          rename_steps(change, log, workspace, plans)
        end
        log.console(change.name_changes? ? "#{change.renamed_from} is #{change.instance_name} everywhere." : "#{change.instance_name}'s DNS name is #{change.dns_to}.")
      end
    end

    # The approved pull request, merged by someone on GitHub: main has the rename, so the run goes on from there. Its merge
    # commit, or nil. Merged at another commit than the approved one, the run stops: Plan again plans main as it is.
    def merged_by_hand!(change, log)
      merge = github.merged_commit(change.pr_number, head: change.approved_head_sha)
      if merge.nil? && github.merged_head(change.pr_number)
        change.merged!(github.merge_of(change.pr_number, branch: change.branch))
        raise Runs::Failure.new("refused", "Pull request ##{change.pr_number} was merged on GitHub at another commit than you approved. Try again to finish the rename")
      end
      return unless merge

      change.merged!(merge)
      log.console("Pull request ##{change.pr_number} was merged on GitHub already, as #{merge[0, 7]}.")
      merge
    end

    # The holds of a merged rename that has none, or not all, as one merged by hand. None once its Terraform is done: a
    # retry takes its own (RenameChange#retry_rename!).
    def hold_merged!(change)
      return if change.rename_applied?

      held = RootHold.where(change_request: change).pluck(:root)
      missing = change.held_roots.reject { held.include?(Tenants::Roots.path(_1)) }
      ChangeRequest.transaction { RootHold.take!(change, missing) } if missing.any?
    rescue ActiveRecord::RecordNotUnique
      raise Runs::Failure.new("refused", "#{ChangeRequest.hold_refusal(change.held_roots, except: change.id) || 'Another change took one of its roots just now.'} Then try again")
    end

    # At once, so an approval that can't be used isn't waited for: checked again under the lock at the merge.
    def rename_blocked!(change)
      reason = change.rename_refusal or return
      refuse_unmerged!(change, "#{reason.delete_suffix('.')}: nothing was merged")
    end

    # The last look before the merge. Whatever stops it, nothing was merged and the change waits again.
    def ready_to_rename!(change, run, log)
      in_workspace(run) do |workspace|
        clone(log, workspace, depth: nil) # whole: the pull request is merged with it
        refuse_unlisted!(change, workspace.join("repo"))
        refuse_taken_dns_name!(change, log, nothing: "nothing was merged")
        problem = rename_ansible.reach(change, log, workspace) || tunnels_refusal(change, log, workspace)
        raise Runs::Failure.new("refused", problem) if problem

        merge_with_main!(change, log, workspace)
        plan_change(log, workspace, change) # refused unless it is the rename alone (Runs::RenameCheck)
      end
    rescue Runs::Failure => e
      raise if e.reason == "interrupted"

      refuse_unmerged!(change, "#{e.message.delete_suffix('.')}. Nothing was merged, and the change waits for your approval again")
    end

    # Why a tunnel couldn't take the new DNS name, from the tunnel role's own check on each, or nil. It changes nothing.
    def tunnels_refusal(change, log, workspace)
      return unless change.dns_changes?

      change.rename_tunnels.lazy.filter_map { |tenant, name| rename_ansible.update_tunnel(change, log, workspace, tenant, name, check: true) }.first
    end

    # The clone of main, with the approved commit merged into it as GitHub would, never pushed: what main will be.
    def merge_with_main!(change, log, workspace, again: "rename again")
      repo = workspace.join("repo").to_s
      remote_git(log, workspace, [ "git", "fetch", "origin", "refs/heads/#{change.branch}" ], chdir: repo)
      raise Runs::Failure.new("refused", "#{change.branch} isn't at the commit you approved any more") unless rev_parse(log, workspace, "FETCH_HEAD") == change.approved_head_sha

      merged = git(log).run([ "git", "merge", "--no-commit", "--no-ff", change.approved_head_sha ], env: committer_env(workspace), chdir: repo, allow_failure: true)
      raise Runs::Failure.new("refused", "main changed the same files since this was opened: reject it, then #{again}") unless merged.zero?
    end

    def rename_ansible = (@rename_ansible ||= RenameAnsible.new(run: @run, integrations: @integrations, credentials: @credentials, ssh_user: @ssh_user))

    # Whether a step isn't done yet.
    def rename_left?(change, step) = change.rename_step.nil? || RenameChange::RENAME_STEPS.index(change.rename_step) < RenameChange::RENAME_STEPS.index(step)

    def rename_steps(change, log, workspace, plans)
      unless change.rename_applied?
        rename_instance(change, log, plans)
        update_rules(change, log)
      end
      move_host_key(change, log, workspace)
      stopped = [ *point_tunnels(change, log, workspace), change_hostname(change, log, workspace) ].compact
      raise Runs::Failure.new("check_failed", stopped.map { "#{_1.delete_suffix('.')}." }.join(" ")) if stopped.any? # what is left is tried again by itself

      steps.done
      change.end_rename!
    end

    # Step 1. A plan tried again with nothing left in this root isn't applied again.
    def rename_instance(change, log, plans)
      left = rename_left?(change, "renamed")
      if left || (plans[change.root] && plans[change.root].summary != "No changes.")
        steps.start(:rename_instance)
        apply_root(change.root, log)
      end
      if left
        ChangeRequest.transaction do
          Instance.rename_records!(change)
          change.update!(rename_step: change.renames_rules? ? "renamed" : "rules_updated") # with no rule there is no more to plan
        end
        log.console("#{change.renamed_from} is #{change.instance_name} in the console, with its history.") if change.name_changes?
      end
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
      return if change.rename_applied?

      steps.start(:rename_rules)
      apply_root(Tenants::Roots::NETWORK, log)
      change.update!(rename_step: "rules_updated")
    end

    # Its pinned SSH host key, for its new name. One that can't be moved stops nothing here: no other key is ever taken, so
    # the hostname step says that it can't get in.
    def move_host_key(change, log, workspace)
      return unless change.dns_changes?

      rename_ansible.move_host_key(log, workspace, change.dns_from, change.dns_to)
    rescue Runs::Failure => e
      raise if e.reason == "interrupted"

      log.console("Its SSH host key wasn't moved to its new name: #{e.message}.")
    end

    # Step 3. A tunnel's configuration names the DNS name alone, so nothing changes in it when only the name did. Returns
    # why each one that didn't work didn't.
    def point_tunnels(change, log, workspace)
      steps.start(:rename_hostnames) if change.left_tunnels.any?
      stopped = change.left_tunnels.filter_map { |tenant, name| tunnel_stopped(change, log, workspace, tenant, name) }
      steps.failed if stopped.any?
      return stopped if change.rename_step == "hostnames_moved"

      ChangeRequest.transaction do
        RootHold.release!(change)
        change.update!(rename_step: "hostnames_moved")
      end
      stopped
    end

    # One that no longer routes to it, on main, has nothing to do.
    def tunnel_stopped(change, log, workspace, tenant, name)
      services = Generated::ServicesFile.path_for(tenant, name)
      there = workspace.join("repo", services).file?
      # With no services file the tunnel is gone only when its own file is too.
      return "#{services} isn't on main, so #{name}'s tunnel wasn't updated" if !there && workspace.join("repo", Generated::TunnelFile.path_for(tenant, name)).file?
      unless there && routes_to?(workspace, tenant, name, change.instance_name)
        log.console("#{name} has no route to #{change.instance_name} any more.")
        return change.rename_done!(tunnels: [ [ tenant, name ] ]) && nil
      end

      why = left_undone { rename_ansible.update_tunnel(change, log, workspace, tenant, name) } and return "#{name}'s tunnel wasn't updated: #{why}"
      change.rename_done!(tunnels: [ [ tenant, name ] ])
      log.console("#{name} now reaches #{change.dns_to}.")
      nil
    end

    def routes_to?(workspace, tenant, name, vm)
      file = workspace.join("repo", Generated::ServicesFile.path_for(tenant, name))
      services = YAML.safe_load(file.read)
      services.is_a?(Hash) && Array(services.dig(ServiceCatalog::TUNNEL, "routes")).any? { _1["vm"] == vm }
    end

    # Step 4. Returns why it didn't work, or nil.
    def change_hostname(change, log, workspace)
      return unless change.hostname_left?

      steps.start(:rename_hostname)
      why = left_undone { rename_ansible.change_hostname(change, log, workspace) }
      return why.tap { steps.failed } if why

      change.rename_done!(hostname: true)
      log.console("The hostname is #{change.instance_name}, and stays #{change.instance_name} after a restart.")
      steps.done
      nil
    end

    # The block's own reason, or why it couldn't be tried. A worker that is stopping tries nothing more.
    def left_undone
      yield
    rescue Runs::Failure => e
      raise if e.reason == "interrupted"

      e.message
    end
  end
end
