module Runs
  # Opens a change's pull request and plans it (P2-APPROVE-APPLY, FR-S.2, FR-2.4): writes the generated files on a new
  # branch from main (Generated::Writer refuses anything else), pushes it, opens the pull request, and plans its head.
  # Read-only on infrastructure. The change then waits for approval with this run's plan: of each root it applies, for a
  # tenant's first change (the host root and the network project, ADR 0021). For a change merged but not
  # applied (its apply failed after the merge), it plans main instead, which already holds the change ("Plan again").
  # For one whose first plan was refused for something outside it (ChangeRequest#replan?), Plan again plans its pull
  # request's head again, as it was pushed (CHANGE-PR-CLEANUP). A volume's Delete goes on by itself, with the approval it
  # had, when its apply stopped before the merge and the plan is still the approved one, or when its volume is gone.
  # A tenant's rules (TenantAccessRequest) may join its change until it is approved, while this prepares it too:
  # prepare_rules.
  class ProposeJob < RunJob
    include TerraformWork
    include ChangeRequestWork
    include VolumeSize
    include RenameFiles
    include DetachWork

    job_type "propose"
    CHANGE_STATE = "proposing"
    parameter :change_request, :change_request, state: %w[proposing]
    limits_concurrency to: 1, key: ->(run_id) { "plan:#{Tenants::Roots.path(Run.find(run_id).root)}" }, duration: 2.hours

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "proposing") do
        restore_power!(change, log) # an instance an earlier run powered off for a Grow, before anything is planned
        refuse_passed_on!(change)
        next plan_main(change, run, log) if change.of_main? # an allow list's save, or Put it back: main as it is (ADR 0025, APPLY-MAIN)
        adopt_rename!(change, log)
        next detach_again(change, run, log) if change.detach? && change.pr_number
        next prepare_rules(change, run, log) if change.joined_from && !change.merged?
        next replan_head(change, run, log) if change.replan_head_sha && !change.merged? && !approved_delete?(change)

        recover_merge(change) if !change.merged? && change.pr_number
        next replan_head(change, run, log, pushed: change.approved_head_sha, on: change.approved_base_sha) if !change.merged? && change.pr_number # an approved Delete's
        next settle_merged_deletion(change, run, log) if change.merged? && change.kind == "tenant_root"
        next plan_main(change, run, log) if change.merged?
        next propose_root_deletion(change, run, log) if change.kind == "tenant_root"

        refuse_static!(change, log) if change.kind == "move" || change.moves_rail?

        in_workspace(run) do |workspace|
          base = clone(log, workspace)
          repo = workspace.join("repo")
          refuse_root_folder!(change, repo)
          check_tenant_removable!(change, workspace, log)
          refuse_unwalled!(change, workspace)
          refuse_used_rail!(change, workspace)
          read_source!(change, workspace, log) if change.kind == "move"
          refuse_lost_aliases!(change, log, nothing: "nothing was pushed")
          prepare_rename!(change, workspace, log)
          refuse_imported!(change, workspace, log) if change.kind == "revert"
          retire_services_file!(change, repo)
          drop_deploy_key!(change, repo)
          list_personal_key!(change, repo)
          carry_key_file!(change, repo)
          refuse_another_key!(change, repo)
          list_old_keys!(change, repo)
          rebuild_volumes_file!(change, repo, log)
          check_volume_size!(change, log)
          git(log).run([ "git", "checkout", "-b", change.branch ], env: base_env(workspace), chdir: repo.to_s)
          written = write_files(change, repo, log)
          next closed_already!(change, run, log, workspace, base) if change.exposure.to_h["operation"] == "remove" && (written - %i[unchanged absent]).empty?

          refuse_recorded_name!(change, log)
          git(log).run([ "git", "add", "--", *change.paths ], env: base_env(workspace), chdir: repo.to_s)
          git(log).run([ "git", "commit", "-m", change.title, "-m", "Change ##{change.id}, from the Homelab Cloud console." ], env: committer_env(workspace), chdir: repo.to_s)
          head = rev_parse(log, workspace, "HEAD")
          remote_git(log, workspace, [ "git", "push", "origin", "HEAD:refs/heads/#{change.branch}" ], chdir: repo.to_s, push: true)
          pull = github.open_pull(branch: change.branch, title: change.title, body: pull_body(change))
          change.update!(pr_number: pull[:number])
          run.update_columns(commit_sha: head)

          plan = replannable(change, head) { plan_change(log, workspace, change) }
          run.update_columns(summary: plan.summary)
          waits_for_approval!(change, run, plan, head_sha: head, base_sha: base, workspace:)
          next if approve_removal!(change, plan, log)

          log.console("#{plan.summary} Waiting for approval: #{pull[:url]}")
        end
      end
    end

    private

    # Plan again for a change whose apply stopped around the merge: GitHub says whether it was merged at the approved head
    # (review R88-2). If it wasn't, there is nothing to plan again: the change fails for good, its pull request is closed
    # by a worker run, and a new request is needed (CHANGE-PR-CLEANUP). But a Delete of an unattached volume is safe to
    # repeat (VOLUME-DELETE-ATTACHED): it stays unmerged here, and its head is planned again.
    def recover_merge(change)
      merge = change.approved_head_sha && github.merged_commit(change.pr_number, head: change.approved_head_sha)
      return if merge.nil? && approved_delete?(change)

      unless merge
        RootHold.release!(change) # a move whose merge's answer was lost kept its holds until now (Runs::MoveWork#merge_move!)
        raise Runs::Final.new("refused", "pull request ##{change.pr_number} wasn't merged: the console closes it; make a new request")
      end

      change.merged!(merge)
    end

    # Try again of a Detach (DetachChange). GitHub is asked first: merged, it goes on under the approval it has, or asks for one
    # when none stands; not merged, the volume is mounted again if this change unmounted it, everything is planned again, and
    # an approval given before doesn't count again.
    def detach_again(change, run, log)
      unless change.merged?
        merged_head = ask_github { github.merged_head(change.pr_number) }
        change.detach_merged!(ask_github { github.merge_of(change.pr_number, branch: change.branch) }, head: merged_head) if merged_head
      end
      if change.merged?
        next_run = change.go_on!(actor: run.starter) if change.approved_plan_hash
        return log.console("Pull request ##{change.pr_number} is merged, and its approval stands: the detach goes on.") if next_run

        in_workspace(run) { |workspace| ask_merged(change, run, log, workspace) }
        return change.applied? ? Runs.refresh_plans!(roots: [ change.root ], actor: Audit::SYSTEM) : nil
      end

      RootHold.release!(change) # kept when the merge's answer was lost
      status = ask_github { github.pull_status(change.pr_number, branch: change.branch) }
      if status != :open
        change.mount_by_run!(actor: Audit::SYSTEM) if change.unmounted?
      elsif change.unmounted?
        in_workspace(run) { |workspace| clone(log, workspace) && mount_again!(change, log, workspace) }
        raise Runs::Failure.new("error", "Couldn't mount #{change.volume_name} again: read the log, then try again") if change.unmounted?
      end
      replan_head(change, run, log, pushed: change.approved_head_sha || change.replan_head_sha || change.head_sha)
    end

    # Only a Detach that left its volume unmounted signs in to the instance here, to mount it again.
    def instance_access_for(change) = ("a volume's Detach mounts it again" if change.detach? && change.unmounted?)

    def approved_delete?(change) = change.kind == "volume_delete" && !change.attached_volume? && change.approved_head_sha.present?

    # Whether an approved Delete goes on without a new approval, in an apply run of its own, which checks everything again:
    # its volume is gone, or nothing is merged yet and the plan is the one approved.
    def goes_on?(change, run, plan, log)
      return false unless approved_delete?(change) && ((@volume_gone && nothing_else?(plan)) || (!change.merged? && plan.approved_as?(change.approved_plan_hash)))

      change.go_on!(actor: run.starter)
      log.console("#{plan.summary} #{@volume_gone ? "#{change.volume_path} was deleted already" : "It's the plan that was approved"}: the Delete goes on.")
      true
    end

    # A plan refused for something outside the change (Runs::Failure#plan_again?, main's network project not applied):
    # the pushed head is kept, so Plan again plans it again rather than the owner making a new request.
    def replannable(change, head)
      yield
    rescue Runs::Failure => e
      change.update_columns(replan_head_sha: head) if e.plan_again? && !e.is_a?(Runs::Final)
      raise
    end

    PULL_GONE = { merged: "was merged outside the console, so main now holds its file: check main, then", closed: "was closed on GitHub:", conflicted: "conflicts with main, so it can never merge:" }.freeze

    # Plan again for a change whose first plan was refused (ChangeRequest#replan?): its pull request must still be open
    # and mergeable, and its branch's head the one pushed, then that head is planned again in a clone of main with the
    # branch fetched. The plan binds to that head and its parent, the main it was made from, as the first plan did: if
    # main moved since, the apply finds it so after the merge (Runs::MainMoved). Anything else ends
    # the change for good, and its pull request is closed. on: the main an approved Delete was approved on. Once main has
    # moved, that head's plan would undo what was applied since, and be refused every time, with no way to reject it.
    def replan_head(change, run, log, pushed: change.replan_head_sha, on: nil)
      refuse_gone_pull!(change)
      in_workspace(run) do |workspace|
        main = clone(log, workspace, depth: (1 unless change.detach?))
        if on && main != on
          raise Runs::Final.new("refused", "main changed after this was approved, so it can't go on: the console closes pull request ##{change.pr_number}. If the volume is still there, delete it again")
        end

        refuse_used_rail!(change, workspace)
        repo = workspace.join("repo")
        before = main_file(change, repo)
        remote_git(log, workspace, [ "git", "fetch", "--depth", "2", "origin", "refs/heads/#{change.branch}" ], chdir: repo.to_s)
        git(log).run([ "git", "checkout", "--detach", "FETCH_HEAD" ], env: base_env(workspace), chdir: repo.to_s)
        head = rev_parse(log, workspace, "HEAD")
        unless head == pushed
          raise Runs::Final.new("refused", "#{change.branch} is at #{head.first(7)}, not the #{pushed.first(7)} the console pushed: nothing was changed; make a new request")
        end

        # The main the change's first commit stands on: a joined branch's head (ACCESS-V3) has the change's own earlier
        # commit under it, never main, so HEAD^1 is only the base of a single-commit branch.
        base = change.base_sha.presence || rev_parse(log, workspace, "HEAD^1")
        run.update_columns(commit_sha: head)
        refuse_taken_names!(change, log)
        base = on_main_now(change, log, workspace, main:, head:) if change.detach?
        plan = replannable(change, head) { plan_head(change, run, log, workspace) }
        run.update_columns(summary: plan.summary)
        next if goes_on?(change, run, plan, log)

        waits_for_approval!(change, run, plan, head_sha: head, base_sha: base, workspace:, **head_facts(change, workspace, before))
        log.console("#{plan.summary} Pull request ##{change.pr_number}'s head, planned again, waits for approval.")
      end
    end

    # A Detach is planned as its apply plans it, merged with main as it is now: its own commit's plan would undo what was
    # applied since, and be refused every time. The main it then stands on.
    def on_main_now(change, log, workspace, main:, head:)
      git(log).run([ "git", "checkout", "--detach", main ], env: base_env(workspace), chdir: workspace.join("repo").to_s)
      merge_with_main!(change, log, workspace, head:, again: "ask for it again")
      main
    end

    def refuse_gone_pull!(change)
      status = github.pull_status(change.pr_number, branch: change.branch)
      raise Runs::Final.new("refused", "pull request ##{change.pr_number} #{PULL_GONE.fetch(status)} make a new request if it's still needed; nothing was planned") unless status == :open
    end

    # Its names, which it didn't hold while it was failed: another's by now, or with a record in Cloudflare. It still
    # offers Plan again, for once the name is free.
    def refuse_taken_names!(change, log)
      taken = HostnameUse.refusal(change)
      raise Runs::Failure.new("refused", "#{taken}: reject this change, then ask for it with another name. Nothing was planned") if taken

      refuse_recorded_name!(change, log, nothing: "nothing was planned", again: "try again")
    end

    # What replan_head plans, and what its summary needs besides: a services change's differ (Runs::ServiceProposeJob).
    def main_file(_change, _repo) = nil

    def plan_head(change, _run, log, workspace) = plan_change(log, workspace, change)

    def head_facts(_change, _workspace, _before) = {}

    # A tenant's rules (TenantAccessRequest; marked by joined_from), which may join the change until it is approved
    # (ACCESS-V3; owner, 2026-12-23: while this run prepares it too). The change's file goes on its branch as a commit,
    # its pull request says what it holds, and its head is planned. Then, under the change's row lock, which each rule that
    # joins takes too: a plan waits for approval only when the file it was made from is still the change's. Rules that
    # joined meanwhile go round again, all of them at once, so a dozen take a few plans and not one each.
    #
    # The branch stands on the main its first commit was made from, so its base stays: the apply plans again if main moved.
    #
    # A failure keeps every rule: on the branch, for Plan again to plan its head (replan_head_sha), or still in the change, for
    # Plan again to write first. joined_from: "operations", the titles not on the branch yet; "pushing" and "base", the
    # commit about to be pushed and its base, so one whose push was cut off is known again.
    def prepare_rules(change, run, log)
      @branch_files = nil
      refuse_gone_pull!(change) if change.replan_head_sha # Plan again of a head that has every rule
      until rules_prepared?(change.reload, run, log)
        log.console("Rules were added meanwhile: preparing them all.")
      end
    rescue Runs::Ended
      raise
    rescue Runs::Failure, StandardError => e # a propose run never parks
      keep_rules!(change, e)
      raise
    end

    def rules_prepared?(change, run, log)
      files = change.files
      in_workspace(run) do |workspace|
        main = clone(log, workspace)
        checkout_rules!(change, workspace, log)
        next false unless push_rules!(change, workspace, log, main)

        run.update_columns(commit_sha: change.head_sha)
        pull = pull_for_rules(change)
        next false if rules_joined?(change, files)

        plan = plan_change(log, workspace, change)
        run.update_columns(summary: plan.summary)
        prepared = change.class.transaction do
          change.reload(lock: true)
          raise Runs::Ended unless change.proposing? # ended elsewhere: a plan never brings it back
          next false unless change.files == files

          waits_for_approval!(change, run, plan, head_sha: change.head_sha, base_sha: change.base_sha, workspace:)
          change.update_columns(joined_from: nil)
        end
        log.console("#{plan.summary} Waiting for approval: #{pull[:url]}") if prepared
        prepared
      end
    end

    def rules_joined?(change, files) = ChangeRequest.where(id: change.id).pick(:files) != files

    # Main's rules file is as closing a port leaves it, so there is no pull request to open: main is planned, and the change counts as
    # merged once that plan waits for approval. Refused, it just failed, and is asked for again.
    def closed_already!(change, run, log, workspace, main)
      log.console("Main has this already. What is left is to apply it.")
      run.update_columns(commit_sha: main)
      plan = on_main { plan_change(log, workspace, change) }
      run.update_columns(summary: plan.summary)
      ChangeRequest.transaction do
        change.merged!(main)
        waits_for_approval!(change, run, plan, head_sha: main, base_sha: nil, workspace:)
      end
      log.console("#{plan.summary} Main waits for approval.")
    end

    # A change's paths to commit. git knows nothing of one that was to be deleted and wasn't there.
    def paths_written(change, written) = change.paths - change.file_operations.zip(written).filter_map { |(_, target), result| target if result == :absent }

    # The change's branch as the console last pushed it, so the new commit follows it, or a new one from main. Anything
    # pushed to it since, by hand or otherwise, refuses the run, with nothing pushed.
    def checkout_rules!(change, workspace, log)
      repo = workspace.join("repo").to_s
      pushing = change.joined_from["pushing"]
      return git(log).run([ "git", "checkout", "-b", change.branch ], env: base_env(workspace), chdir: repo) unless change.head_sha || (pushing && pushed_before?(change, workspace, log))

      remote_git(log, workspace, [ "git", "fetch", "--depth", "2", "origin", "refs/heads/#{change.branch}" ], chdir: repo)
      head = rev_parse(log, workspace, "FETCH_HEAD")
      unless [ change.head_sha, pushing ].compact.include?(head)
        raise Runs::Failure.new("refused", "#{change.branch} isn't at the commit the console last pushed (#{(change.head_sha || pushing).first(7)}): nothing was pushed")
      end

      git(log).run([ "git", "checkout", "-B", change.branch, head ], env: base_env(workspace), chdir: repo)
      # With no base known, its plan was refused before it ever waited: one commit, whose parent is the main it was made from.
      change.update_columns(head_sha: head, base_sha: change.base_sha || change.joined_from["base"] || rev_parse(log, workspace, "FETCH_HEAD^1"))
    end

    # Whether the branch is on GitHub: a first push whose answer never came may have been made or not.
    def pushed_before?(change, workspace, log)
      out = workspace.join("branch")
      remote_git(log, workspace, [ "git", "ls-remote", "origin", "refs/heads/#{change.branch}" ], chdir: workspace.join("repo").to_s, stdout_to: out.to_s)
      out.read.present?
    end

    # The change's file as a commit on its branch, pushed; nothing when the branch has it already. False when there was
    # nothing to push at all, and rules joined meanwhile.
    def push_rules!(change, workspace, log, main)
      repo = workspace.join("repo")
      operations = change.joined_from["operations"] || [ change.joined_from["operation_title"] ].compact # from before 2026-12-23
      written = write_files(change, repo, log, joined: true).any? { !%i[unchanged absent].include?(_1) }
      return end_empty!(change) unless written || change.head_sha

      if written
        said = operations.one? ? operations.first : change.title
        git(log).run([ "git", "add", "--", *change.paths ], env: base_env(workspace), chdir: repo.to_s)
        git(log).run([ "git", "commit", "-m", said, "-m", "Change ##{change.id}, from the Homelab Cloud console." ], env: committer_env(workspace), chdir: repo.to_s)
        head = rev_parse(log, workspace, "HEAD")
        base = change.base_sha || main
        joined_from!(change) { _1.merge("pushing" => head, "base" => base) }
        remote_git(log, workspace, [ "git", "push", "origin", "HEAD:refs/heads/#{change.branch}" ], chdir: repo.to_s, push: true)
        change.update_columns(head_sha: head, base_sha: base)
      end
      @branch_files = change.files
      joined_from!(change) { _1.except("pushing", "base").merge("operations" => _1["operations"].to_a.drop(operations.size)) }
      true
    end

    # Ends a change whose rules were all taken out before anything was pushed: under the row's lock, so a rule either joined
    # before, and goes round again (false), or finds the change ended.
    def end_empty!(change)
      files = change.files
      said = "every rule in it was taken out again, so there's nothing to change"
      ended = change.class.transaction do
        change.reload(lock: true)
        raise Runs::Ended unless change.proposing?
        next false unless change.files == files

        change.update_columns(joined_from: nil, replan_head_sha: nil)
        change.failed!(from: "proposing", message: said, final: true)
      end
      raise Runs::Final.new("refused", said) if ended

      false
    end

    # A rule that joins writes joined_from too, so each write of it takes the row's lock and starts from what is there. The
    # change this run works from keeps its own file and title.
    def joined_from!(change)
      ChangeRequest.transaction do
        row = ChangeRequest.lock.find(change.id)
        row.update_columns(joined_from: yield(row.joined_from.to_h))
      end
    end

    def pull_for_rules(change)
      return github.update_pull(change.pr_number, branch: change.branch, title: change.title, body: pull_body(change)) if change.pr_number

      github.open_pull(branch: change.branch, title: change.title, body: pull_body(change)).tap { change.update!(pr_number: _1[:number]) }
    end

    # What a failure leaves, for Plan again, unless it ends the change for good (Runs::Final).
    def keep_rules!(change, error)
      ChangeRequest.transaction do
        change.reload(lock: true)
        next unless change.proposing?
        next change.update_columns(replan_head_sha: nil, joined_from: nil) if error.is_a?(Runs::Final)
        next unless change.pr_number && @branch_files == change.files # or it still holds rules its branch doesn't

        change.update_columns(replan_head_sha: change.head_sha, joined_from: nil)
      end
    end

    def plan_main(change, run, log)
      in_workspace(run) do |workspace|
        main = clone(log, workspace)
        run.update_columns(commit_sha: main)
        refuse_unapplied!(change)
        plan = on_main { plan_change(log, workspace, change) }
        next nothing_to_put_back!(change, log) if as_it_should_be?(change, plan)

        refuse_stuck_volumes!(change, plan.new_volume_files)
        run.update_columns(summary: plan.summary)
        next if goes_on?(change, run, plan, log)

        waits_for_approval!(change, run, plan, head_sha: main, base_sha: nil, workspace:)
        log.console("#{plan.summary} #{planned_main(change)} waits for approval.")
      end
    end

    def planned_main(change)
      return "Main as it is" if change.puts_back? || change.sets_up_access?

      change.of_main? ? "Main as it is, with allow list #{change.access_list['name']}'s new addresses," : "Main, with the change merged,"
    end

    # Put it back would do a merged change's work without its own checks and order.
    def refuse_unapplied!(change)
      change.put_back_refusal&.then { raise Runs::Failure.new("refused", "#{_1.delete_suffix('.')}. Nothing was planned") }
    end

    # A legacy tenant's deletion (LEGACY-TENANT-DELETE, ADR 0023 point 3): on main, its folder and state checked and its
    # root planned (ChangeRequestWork#check_root_deletion!), then one commit deleting the whole folder, through the writer,
    # which checks the deletion's refusals again under the request lock. The plan waiting for approval is the root's on
    # that commit's parent, main: the folder can't be planned once it's gone.
    def propose_root_deletion(change, run, log)
      in_workspace(run) do |workspace|
        base = clone(log, workspace)
        repo = workspace.join("repo")
        plan = check_root_deletion!(change, run, workspace, log)
        run.update_columns(commit_sha: base)
        git(log).run([ "git", "checkout", "-b", change.branch ], env: base_env(workspace), chdir: repo.to_s)
        deleted = begin
          Generated::Writer.new(repo).delete_root(change.paths.first, change:)
        rescue Generated::Refused => e
          raise Runs::Failure.new("refused", e.message)
        end
        deleted.each { log.console("Deleted #{_1}") }
        git(log).run([ "git", "add", "--", *change.paths ], env: base_env(workspace), chdir: repo.to_s)
        git(log).run([ "git", "commit", "-m", change.title, "-m", "Change ##{change.id}, from the Homelab Cloud console." ], env: committer_env(workspace), chdir: repo.to_s)
        head = rev_parse(log, workspace, "HEAD")
        remote_git(log, workspace, [ "git", "push", "origin", "HEAD:refs/heads/#{change.branch}" ], chdir: repo.to_s, push: true)
        pull = github.open_pull(branch: change.branch, title: change.title, body: root_deletion_body(change, deleted))
        change.update!(pr_number: pull[:number])
        waits_for_approval!(change, run, plan, head_sha: head, base_sha: base, workspace:)
        log.console("#{plan.summary} (#{Tenants::Roots.path(change.root)} on main, before the deletion) Waiting for approval: #{pull[:url]}")
      end
    end

    # A deletion merged whose apply stopped before it was marked applied: there is nothing to plan again. It's marked
    # applied, as its apply would have, once main has no folder left (ChangeRequestWork#settle_root_deletion!).
    def settle_merged_deletion(change, run, log)
      in_workspace(run) do |workspace|
        main = clone(log, workspace)
        run.update_columns(commit_sha: main)
        settle_root_deletion!(change, run.starter, workspace, log, revision: main)
      end
    end

    def root_deletion_body(change, deleted)
      label = Tenants::Roots.label(change.root)
      "Change ##{change.id}, requested in the Homelab Cloud console.\n\n" \
        "Deletes the emptied legacy tenant #{label}'s whole root folder, `#{change.paths.first}/`, hand-written files included (LEGACY-TENANT-DELETE, ADR 0023 point 3, " \
        "the owner's one exception to ADR 0004). Its state holds no managed resource, read under the root's lock, and its plan on main, this commit's parent, " \
        "shows no changes. Nothing is applied: once merged, the tenant is marked deleted. The state object `#{Tenants::Roots.state_prefix(change.root)}/default.tfstate` " \
        "stays in the bucket, empty, for the owner to delete by hand.\n\n" \
        "The console merges this pull request only after its plan is approved with a second factor, once its checks pass again (FR-S.2).\n\n" \
        "Deleted files:\n#{deleted.map { "- `#{_1}`" }.join("\n")}"
    end

    # A moving VM must take its address from DHCP (review of ACCESS-SEGMENTS part 3): a static one keeps its old /24
    # address on the tenant's VLAN, and the move stops waiting for a tenant address. Refused when its guest tools say
    # it's static; only a warning when they don't say, or vSphere can't be read (the plan reads it next).
    def refuse_static!(change, log)
      name = change.instance_name
      guest = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! || raise(Runs::Ended) })
      case guest.dhcp(name)
      when false
        raise Runs::Failure.new("refused", "#{name}'s guest tools report a static address: it wouldn't take one from #{change.target_label}'s DHCP")
      when nil then log.console("#{name}'s guest tools don't say whether it uses DHCP: make sure it does, or the move stops waiting for its tenant address.")
      end
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      log.console("Couldn't ask vSphere whether #{name} uses DHCP (#{log.mask(e.message)}): make sure it does before approving.")
    end

    # A tenant's root folder on main already (TENANT-CREATE's edge case: left by hand, or by an earlier change): the
    # console never writes into a folder it didn't make, so the change is refused, naming it.
    def refuse_root_folder!(change, repo)
      return if !change.writes_root? || change.tenant_rail

      # A new tenant never takes over the deploy key of one that had its name.
      key = Generated::DeployKeyFile.path_for(change.tenant_key)
      raise Runs::Failure.new("refused", "#{key} is already on main: remove it in a reviewed pull request first") if change.tenant_step == "create" && (repo.join(key).exist? || repo.join(key).symlink?)

      folder = Tenants::Roots.path(change.tenant_key)
      return unless repo.join(folder).exist? || repo.join(folder).symlink?

      again = change.tenant_step == "root" ? "Write its root again" : "create the tenant again"
      raise Runs::Failure.new("refused", "#{folder}/ is already on main: remove it in a reviewed pull request first, then #{again}")
    end

    # What a move carries from its source, read from main when it's proposed (TENANT-MOVE): its DNS record's import ID,
    # from the source's state at module.<vm>.cloudflare_record.this[0] (terraform state pull, the state bucket's key
    # alone), and its services file's bytes, unchanged. Recorded on the change, so the commit, a revert and a later
    # look all use the same. A source state with VM-ONE-SHAPE's old addresses, not applied yet, is refused.
    def read_source!(change, workspace, log)
      name = change.instance_name
      dir = scratch(workspace)
      resources = Runs::TerraformLock.hold(change.source_root) { pulled_state(log, dir, root_dir(dir, change.source_root)) }.select { _1["mode"] == "managed" }
      vm = resources.find { _1["module"] == "module.#{name}" && _1["type"] == "vsphere_virtual_machine" }
      record = resources.find { _1["module"] == "module.#{name}" && _1["type"] == "cloudflare_record" }
      if vm.nil? || record.nil?
        raise Runs::Failure.new("refused", "#{change.source_label}'s state has no #{vm ? 'DNS record' : 'instance'} at module.#{name}: refresh, and move an instance the console sees in its state")
      end
      if vm["name"] != "this" || record["name"] != "this" || record.dig("instances", 0, "index_key") != 0
        raise Runs::Failure.new("refused", "Apply #{change.source_label} once to record VM-ONE-SHAPE's moves first: its state still has module.#{name}'s old addresses")
      end

      attributes = record.dig("instances", 0, "attributes").to_h
      record_id = [ attributes["zone_id"], attributes["id"] ].join("/")
      raise Runs::Failure.new("refused", "#{name}'s DNS record in #{change.source_label}'s state has no zone and record ID to import") unless Generated::MoveFiles::RECORD_ID.match?(record_id)

      files = change.files.map do |file|
        next file.merge("import" => file["import"].merge("record_id" => record_id)) if file.key?("import")
        next file unless file.key?("services")

        file.merge("services" => file["services"].merge("content" => source_services(change, workspace)))
      end
      change.update!(files:)
      log.console("#{name}'s record imports as #{record_id}#{', and its services file moves unchanged' if change.moves_services?}.")
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    def source_services(change, workspace)
      path = Generated::ServicesFile.path_for(change.source_root, change.instance_name)
      file = workspace.join("repo", path)
      text = file.file? && !file.symlink? ? file.read : nil
      raise Runs::Failure.new("refused", "#{path} isn't on main as the console wrote it: nothing was pushed") unless Generated::Header.state(text) == :intact

      text
    end

    # A revert (TENANT-MOVE) only while the target's state holds nothing under module.<vm>: read under the target's lock
    # and recorded on the move, which then offers Abandon again if something is there.
    def refuse_imported!(change, workspace, log)
      move = change.move_change_request
      dir = scratch(workspace)
      held = Runs::TerraformLock.hold(change.root) { state_list(log, dir, root_dir(dir, change.root)) }.select { _1.start_with?("module.#{change.instance_name}.") }
      move.update_columns(move_target_state: held, move_checked_at: Time.current)
      return log.console("#{change.target_label}'s state holds nothing of #{change.instance_name}: its files can go back.") if held.empty?

      raise Runs::Failure.new("refused", "#{change.target_label}'s state holds #{held.first(3).to_sentence}: abandon the move's import first, then revert")
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    # VOLUME-DISKS: a volumes file is written again from main's own files, never from what the web app last recorded. An
    # Attach's keeps what main's volumes file holds but the volume it takes. A retire's holds what main's volumes file of
    # its name holds and every volume main's instance file declares, whatever the change was opened with: one with a
    # volume on main writes the file even if the console hadn't seen the volume yet, and one with none on main writes
    # none.
    #
    # An unattached volume's Grow or Delete (VOLUME-DISKS part 3) keeps what main's volumes file holds, with that volume
    # grown to the size asked or without it.
    def rebuild_volumes_file!(change, repo, log)
      return rebuild_request_volumes_files!(change, repo, log) if change.kind == "request"
      return unless %w[volume_attach volume_detach retire].include?(change.kind) || (ChangeRequest::VOLUME_CHANGE_KINDS.include?(change.kind) && !change.attached_volume?)

      entry = change.files.index { _1.key?("volumes") }
      name = change.kind == "retire" ? change.instance_name : change.files[entry]["volumes"]["name"]
      path = Generated::VolumesFile.path_for(change.root, name)
      held = main_volumes(repo, path)
      kept = if ChangeRequest::VOLUME_CHANGE_KINDS.include?(change.kind)
        raise Runs::Failure.new("refused", "#{path} on main doesn't hold #{change.volume_path}: nothing was pushed") if held.none? { _1["path"] == change.volume_path }

        held.filter_map { _1["path"] == change.volume_path ? (_1.merge("size_gb" => change.grown_to) if change.kind == "volume_grow") : _1 }
      elsif change.kind == "volume_attach"
        taken = Array(change.files.first.dig("write", "volumes")).map { _1["path"] }
        raise Runs::Failure.new("refused", "#{path} on main doesn't hold the volume this change attaches: nothing was pushed") if held.none? { taken.include?(_1["path"]) }

        attached = held.index_by { _1["path"] }
        write = change.files.first["write"]
        change.files = [ { "write" => write.merge("volumes" => write["volumes"].map { folder_as_on_main(_1, attached[_1["path"]]) }) }, *change.files.drop(1) ]
        held.reject { taken.include?(_1["path"]) }
      elsif change.detach?
        file = Generated::Writer.path_for(change.root, name)
        own = main_volumes(repo, file).find { _1["path"] == change.volume_path } or raise Runs::Failure.new("refused", "#{file} on main doesn't have #{change.volume_path}: nothing was pushed")
        held.reject { _1["path"] == change.volume_path } + [ Generated::InstanceFile.volume_values(own) ]
      else
        own = main_volumes(repo, change.files.first["delete"]).reject { |volume| held.any? { _1["path"] == volume["path"] } }
        own.empty? ? [] : held + own # no volume of its own: its volumes file, if any, stays as it is
      end.sort_by { _1["path"] }
      files = change.files.dup
      if kept.empty? && change.kind == "retire"
        files.delete_at(entry) if entry
      else
        files[entry || files.size] = { "volumes" => { "name" => name, "volumes" => kept } }
      end
      return if files == change.files && !change.files_changed?

      change.update!(files:)
      log.console("#{path} is written from main's files: #{kept.map { _1['path'] }.to_sentence.presence || 'no volume'}.")
    end

    # A volume with its create_directories as main has it (Generated::InstanceFile.volume_values), when main has the volume.
    def folder_as_on_main(volume, held) = held ? volume.except("create_directories").merge(held.slice("create_directories")) : volume

    # A retired instance's services file goes with its instance file, right after it: left behind, it would configure an
    # instance that doesn't exist, and Console CI refuses it. Main decides, whatever the console last recorded: one that
    # is there is deleted (Generated::Writer refuses one edited by hand), and one that isn't has nothing to delete.
    def retire_services_file!(change, repo)
      return unless change.kind == "retire"

      deletes = [ Generated::InstanceKeyFile, Generated::OldKeysFile, Generated::ServicesFile ].map { { "delete" => _1.path_for(change.root, change.instance_name) } }
      there = deletes.select { |delete| repo.join(delete["delete"]).then { _1.exist? || _1.symlink? } }
      files = [ change.files.first, *there, *(change.files.drop(1) - deletes) ]
      change.update!(files:) unless files == change.files
    end

    # An instance's deploy key, and the list of those taken off it, go where the instance does (InstanceKey), as main has them: under its new name, into its new tenant, or
    # back to the one it came from.
    def carry_key_file!(change, repo)
      from, to = case change.kind
      when "rename" then [ [ change.root, change.renamed_from ], [ change.root, change.instance_name ] ] if change.name_changes?
      when "move" then [ [ change.source_root, change.instance_name ], [ change.root, change.instance_name ] ]
      when "revert" then [ [ change.root, change.instance_name ], [ change.source_root, change.instance_name ] ]
      end
      return unless from

      key = Generated::InstanceKeyFile.read(repo, *from)
      old = Generated::OldKeysFile.read(repo, *from)
      gone, old_gone = [ Generated::InstanceKeyFile, Generated::OldKeysFile ].map { { "delete" => _1.path_for(*from) } }
      files = change.files.reject { _1.key?("deploy_key") || _1.key?("old_keys") || [ gone, old_gone ].include?(_1) }
      files += [ { "deploy_key" => { "tenant" => to.first, "name" => to.last, "public_key" => key } }, gone ] if key
      files += [ { "old_keys" => { "tenant" => to.first, "name" => to.last, "keys" => old } }, old_gone ] if repo.join(old_gone["delete"]).exist?
      change.update!(files:) unless files == change.files
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", "#{e.message} Nothing was pushed")
    end

    # The deploy keys that are taken off the instance, as main lists them, with the one whose place this change's key takes, and those that
    # one took the place of by hand (InstanceKey.going). Its own key is none of them, though it was taken off before.
    def list_old_keys!(change, repo)
      return list_removed_key!(change, repo) if change.removes_key?
      return unless change.kind == "deploy_key" && (key = change.instance_key)

      was = Generated::OldKeysFile.read(repo, change.root, key["name"])
      now = was + change.replaced_keys.map { { "fingerprint" => _1, "on" => Date.current.iso8601 } }
      now = now.uniq { _1["fingerprint"] }.reject { _1["fingerprint"] == Integrations::InstanceAccess.fingerprint(key["public_key"]) }
      list = { "old_keys" => { "tenant" => change.root, "name" => key["name"], "keys" => now } }
      change.update!(files: [ change.files.first, (list unless now == was) ].compact)
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", "#{e.message} Nothing was pushed")
    end

    # A removal takes the very key off that its instance has, as whoever asked for it saw it, and those it took the place of by hand
    # (InstanceKey.going). One that was a tenant's has no file of its own
    # yet, so it is only listed.
    def list_removed_key!(change, repo)
      name = change.instance_name
      kept = Instance.current.find_by(tenant: change.root, name:)&.deploy_key or raise Runs::Failure.new("refused", "#{name} has no deploy key any more: nothing was pushed")
      key = Generated::InstanceKeyFile.read(repo, change.root, name)
      raise Runs::Failure.new("refused", "main has another deploy key for #{name} than the one that was removed: nothing was pushed") if key ? key != kept["public_key"] : kept["main_at"]

      going = [ *kept["instead_of"], kept["fingerprint"] ]
      others = Generated::OldKeysFile.read(repo, change.root, name).reject { going.include?(_1["fingerprint"]) }
      list = { "old_keys" => { "tenant" => change.root, "name" => name, "keys" => [ *others, *going.map { { "fingerprint" => _1, "on" => Date.current.iso8601 } } ] } }
      change.update!(files: [ ({ "delete" => Generated::InstanceKeyFile.path_for(change.root, name) } if key), list ].compact)
    end

    # Whoever removed the key gave a new code for it: a change that does nothing but take that key out of git has that code for its approval
    # (ADR 0001's exception; InstanceKey.removal_allows, SshKey.removal_allows). Any other waits for an approval, as ever.
    def approve_removal!(change, plan, log)
      only = change.removes_common_key? || (change.removes_key? && change.files.first.key?("delete"))
      return false unless only && change.unmoved_files.empty? && plan.does_nothing?

      approved = change.with_lock do
        by = (change.removes_common_key? ? SshKey : InstanceKey).removal_allows(change) and change.approve!(actor: by, plan_hash: change.plan_hash)
      end
      return false unless approved

      log.console("It only takes the key out of git: the code that was given for it approves it.")
      true
    end

    # Main has another deploy key for the instance than the console has: someone put it there. No first boot gets it before it was looked at.
    def refuse_another_key!(change, repo)
      return unless change.kind == "rebuild"

      key = Generated::InstanceKeyFile.read(repo, change.root, change.instance_name) or return
      return if InstanceKey.approved?(key, tenant: change.root, name: change.instance_name)

      raise Runs::Failure.new("refused", "main has a deploy key for #{change.instance_name} that nobody made in this console: look at it in the instance's Settings. Nothing was pushed")
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", "#{e.message} Nothing was pushed")
    end

    # A deleted tenant's deploy key goes with its last change, when main has it (SSH-KEYS).
    def drop_deploy_key!(change, repo)
      return unless change.kind == "tenant" && change.tenant_step == "remove" && !change.tenant_rail # a dropped rail leaves the tenant

      delete = { "delete" => Generated::DeployKeyFile.path_for(change.tenant_key) }
      change.update!(files: [ *change.files, delete ]) if repo.join(delete["delete"]).exist? && change.files.exclude?(delete)
    end

    # A key for every instance (SSH-KEYS) goes to main's own list, as it is then, or off it. The list of removed ones has it, or no longer.
    def list_personal_key!(change, repo)
      return unless change.kind == "ssh_key"

      # The console never edits shared.tfvars, and the two lists must stay the same while both are there.
      if Generated::PersonalKeysFile.shared_lines(repo)
        raise Runs::Failure.new("refused", "#{Generated::PersonalKeysFile::SHARED} still lists the keys too, for the console's last release: take the list out there first. Nothing was pushed")
      end

      values = change.files.first["personal_keys"]
      values = values.merge("add" => values["add"].merge("public_key" => console_rotation!(change).made!)) if change.rotates_consoles_key?
      lines = Generated::PersonalKeysFile.read(repo)
      was = Generated::RemovedKeysFile.read(repo)
      lines, now = change.removes_common_key? ? without_key(change, lines, was) : with_key(values["add"], lines, was)
      change.update!(files: [ { "personal_keys" => values.merge("lines" => lines) }, ({ "removed_keys" => { "keys" => now } } unless now == was) ].compact)
      SshKey.leave!(change) if change.removes_common_key?
    rescue Generated::Refused => e
      raise Runs::Failure.new("refused", "#{e.message} Nothing was pushed")
    end

    def console_rotation!(change) = ConsoleKeyRotation.current&.then { _1 if _1.change_request_id == change.id } || raise(Runs::Failure.new("refused", "the rotation has ended: nothing was pushed"))

    # One that rotates another takes its place, and that one goes with those that were taken off. The console's own old one stays beside the
    # new one, until the console has signed in with that everywhere (ConsoleKeyRotation).
    def with_key(key, lines, was)
      raise Runs::Failure.new("refused", "main has that key already: nothing was pushed") if lines.any? { _1.start_with?("#{key['public_key']} ") }

      line, old = "#{key['public_key']} #{key['name']}", (key["rotates"] unless key["console"])
      was = was.reject { [ Integrations::InstanceAccess.fingerprint(key["public_key"]), old ].include?(_1["fingerprint"]) }
      return [ [ *lines, line ], was ] unless old
      raise Runs::Failure.new("refused", "main hasn't got the key that it takes the place of: nothing was pushed") if lines.none? { Integrations::InstanceAccess.fingerprint(_1) == old }
      raise Runs::Failure.new("refused", "that is the console's own key: nothing was pushed") if old == Integrations::InstanceAccess.current

      [ lines.map { Integrations::InstanceAccess.fingerprint(_1) == old ? line : _1 }, [ *was, { "fingerprint" => old, "name" => key["name"], "on" => Date.current.iso8601 } ] ]
    end

    # Never the console's own, nor the last one but the console's, whatever the console's database had.
    def without_key(change, lines, was)
      gone, left = lines.partition { Integrations::InstanceAccess.fingerprint(_1) == change.removes_common }
      raise Runs::Failure.new("refused", "main hasn't got that key: nothing was pushed") if gone.empty? && !change.removes_consoles_key?
      raise Runs::Failure.new("refused", "that is the console's own key: nothing was pushed") if change.removes_common == Integrations::InstanceAccess.current
      raise Runs::Failure.new("refused", "it is the last key on main but the console's own: nothing was pushed") if left.all? { SshKey.console_was?(Integrations::InstanceAccess.fingerprint(_1)) }

      entry = { "fingerprint" => change.removes_common, "name" => change.files.first["personal_keys"]["remove"]["name"], "on" => Date.current.iso8601 }
      [ left, [ *was.reject { _1["fingerprint"] == change.removes_common }, entry ] ]
    end

    # A request's attached volumes (VOLUME-DISKS part 4): each volumes file they leave, written again from main's, without
    # them, or deleted with its last. Main's file must hold every volume the request takes from it (attaches), and nothing
    # the console doesn't know of; each attached volume's size is main's.
    def rebuild_request_volumes_files!(change, repo, log)
      return unless change.files.any? { _1.key?("volumes") }

      held_now = {}
      files = change.files.map do |file|
        next file unless file.key?("volumes")

        entry = file["volumes"]
        path = Generated::VolumesFile.path_for(change.root, entry["name"])
        held = main_volumes(repo, path)
        missing = entry["attaches"] - held.map { _1["path"] }
        raise Runs::Failure.new("refused", "#{path} on main doesn't hold #{missing.to_sentence}, which this request attaches: nothing was pushed") if missing.any?

        unknown = held.map { _1["path"] } - entry["attaches"] - Array(entry["volumes"]).map { _1["path"] }
        if unknown.any?
          raise Runs::Failure.new("refused", "#{path} on main holds #{unknown.to_sentence}, which the console doesn't know of: refresh, then request again. Nothing was pushed")
        end

        held.each { held_now[_1["path"]] = _1 if entry["attaches"].include?(_1["path"]) }
        kept = held.reject { entry["attaches"].include?(_1["path"]) }.sort_by { _1["path"] }
        log.console("#{path} is written from main's files: #{kept.map { _1['path'] }.to_sentence.presence || 'no volume'}.")
        { "volumes" => entry.merge("volumes" => kept) }
      end
      write = files.first["write"]
      volumes = write["volumes"].map do |volume|
        size = held_now.dig(volume["path"], "size_gb") || volume["size_gb"]
        log.console("#{volume['path']} is #{size} GB on main, not #{volume['size_gb']} GB: its size is main's.") if size != volume["size_gb"]
        folder_as_on_main(volume, held_now[volume["path"]]).merge("size_gb" => size)
      end
      files[0] = { "write" => write.merge("volumes" => volumes) }
      change.update!(files:) unless files == change.files
    end

    # The volumes a file on main declares, in the console's form, or none when it isn't there. A link or anything but a
    # regular file there is refused, never read as absent.
    def main_volumes(repo, path)
      file = repo.join(path)
      return [] unless file.exist? || file.symlink?
      raise Runs::Failure.new("refused", "#{path} on main isn't a regular file: nothing was pushed") if file.symlink? || !file.file?

      text = file.read
      raise Runs::Failure.new("refused", "#{path} isn't on main as the console wrote it: nothing was pushed") unless Generated::Header.state(text) == :intact

      Generated::VolumesFile.parse(text)
    end

    # joined: a tenant's rules, whose branch may have the file already. Returns what became of each file.
    def write_files(change, repo, log, joined: false)
      refuse_unknown_sign_ins!(change, repo)
      drop_moved_blocks!(change, repo, log)
      writer = Generated::Writer.new(repo)
      operations = change.file_operations
      operations.each_with_index.map do |(operation, target), i|
        later = operations.drop(i + 1).map { |op, other| op == :write ? other.path : other }
        result = operation == :write ? writer.write(target, leaving: later) : writer.delete(target)
        refuse_unexpected!(change, operation, target, result) unless joined || target.is_a?(Generated::DeployKeyFile) || key_file_expected?(change, operation, target, result) || change.kind == "ssh_key" || root_file_expected?(change, operation, target, result)
        log.console("#{result.to_s.humanize} #{operation == :write ? target.path : target}")
        result
      end
    rescue Generated::Refused => e
      log.console(e.diff) if e.diff
      raise Runs::Failure.new("refused", e.message)
    end

    # Main has sign-ins that the console doesn't know, as after its database was restored: a file written from what it knows would take them
    # away. A retire's go with the instance, and its page lists them.
    def refuse_unknown_sign_ins!(change, repo)
      return if change.kind == "retire"

      touched = AccessControl.entries(change)
      written = touched.flat_map { |_, hostnames| Array(hostnames).pluck("hostname") }
      touched.each do |path, _|
        file = repo.join(path)
        next unless file.file?

        unknown = Generated::AccessControlFile.read(file.read).pluck("hostname") - Array(AccessControl.before(change, path).first).pluck("hostname") - written
        next if unknown.empty?

        raise Runs::Failure.new("refused", "main has #{unknown.one? ? 'a sign-in' : 'sign-ins'} for #{unknown.to_sentence} on #{AccessControl.owner(path).last} that the console doesn't know, as after a restored backup, and this change would take #{unknown.one? ? 'it' : 'them'} away. Nothing was changed")
      end
    end

    # What each kind of change must find on main: a requested VM is new, so its file isn't there yet (review R89-6); a
    # resize changes a VM that exists, so its file is; a retire removes a file that is. Anything else would create or
    # destroy a VM the operator didn't ask for (P2-RESIZE-RETIRE).
    # A services change writes an instance's services file, new or changed (P4-INSTALL).
    # A move, its tidy change and its revert (TENANT-MOVE) find every file they write new, but the access file, and
    # every file they delete there.
    # A retire's volumes file is new, or holds volumes kept before (VOLUME-DISKS); an Add or Attach changes an instance
    # file on main, and an Attach its volume's volumes file, or deletes it with its last volume.
    # A rebuild changes the file of an instance that exists: its marker, always new, and its image (VOLUME-REBUILD).
    EXPECTED = { "request" => [ :created ], "resize" => [ :updated ], "rebuild" => [ :updated ], "retire" => %i[deleted created updated], "volume_add" => [ :updated ], "volume_attach" => %i[updated deleted],
                 "volume_grow" => [ :updated ], "volume_delete" => %i[updated deleted], "volume_detach" => %i[updated created],
                 "services" => %i[created updated], "access" => %i[created updated deleted], "access_migrate" => %i[created deleted],
                 "tenant" => [ :updated ], "access_control" => %i[created updated deleted] }.freeze

    # An instance's deploy key (InstanceKey): written new, in the place of the one it replaces, or as main has it already, and deleted
    # where it is. The list of those that were taken off it is main's, with this change's (list_old_keys!, carry_key_file!).
    def key_file_expected?(change, operation, target, result)
      return true if target.is_a?(Generated::OldKeysFile) || Generated::OldKeysFile::PATH.match?(target.to_s)
      return false unless target.is_a?(Generated::InstanceKeyFile) || Generated::InstanceKeyFile::PATH.match?(target.to_s)
      return true if result == :deleted || (result == :created && operation == :write) || (result == :unchanged && change.kind != "deploy_key") || (result == :updated && change.replaces_key)

      path = operation == :write ? target.path : target
      raise Runs::Failure.new("refused", "#{path} #{result == :unchanged ? 'is on main already: nothing to add' : "isn't on main"}")
    end

    # A tenant's root files (TENANT-CREATE): written new by change 1 or Write its root, deleted by its deletion's last
    # change. Raises when a root file isn't as its step expects; true when the result is the expected one; false for the
    # tenants file, which EXPECTED checks.
    def root_file_expected?(change, operation, target, result)
      root_file = operation == :write ? target.is_a?(Generated::TenantRoot::File) : [ Generated::TenantRoot::PATH, Generated::DeployKeyFile::PATH ].any? { _1.match?(target.to_s) }
      return false unless change.kind == "tenant" && root_file
      return true if result == (operation == :write ? (change.tenant_rail ? :updated : :created) : :deleted)

      # A write never finds its file: refuse_root_folder! refused a root folder already on main. A delete may not.
      raise Runs::Failure.new("refused", "#{operation == :write ? target.path : target} isn't as the #{change.tenant_step} step expects on main (#{result}): nothing was pushed")
    end

    def refuse_unexpected!(change, operation, target, result)
      return if operation == :write && target.is_a?(Generated::Moved::Dropped) # read from main just now
      return refuse_unexpected_move!(change, operation, target, result) if ChangeRequest::MOVE_KINDS.include?(change.kind)
      return refuse_unexpected_rename!(change, operation, target, result) if change.kind == "rename"
      return if change.closes_reach? && Generated::TenantAccessFile::PATH.match?(operation == :write ? target.path : target.to_s) && %i[unchanged absent].include?(result) # main's was changed back
      return refuse_unexpected_rules!(target, result) if operation == :write && target.is_a?(Generated::TenantAccessFile) && (change.reach_rules.any? || change.kind == "tenant") # its first rules too
      return if change.tenant_rail && operation == :delete && result == :deleted # its tenant's last rules went with it (RailDrop)
      return refuse_unexpected_rail_move!(target, result) if change.moves_rail?
      return if EXPECTED.fetch(change.kind).include?(result)
      return if change.exposure && %i[unchanged absent].include?(result) # closed_already!
      return if change.kind == "services" && operation == :delete && result == :deleted # Cloudflare Tunnel's Remove (CLOUDFLARE-TUNNEL-SERVICE), or a tenant's last rules (PostgresUse)
      # A request's attached volumes leave their volumes files (VOLUME-DISKS part 4), which main has.
      return if change.kind == "request" && Generated::VolumesFile::PATH.match?(operation == :write ? target.path : target.to_s) && %i[updated deleted].include?(result)

      path = operation == :write ? target.path : target
      name = change.instance_name
      raise Runs::Failure.new("refused", {
        "request" => "#{path} is already on main: #{name} exists or was requested before",
        "resize" => result == :unchanged ? "#{path} already has this size on main: nothing to resize" : "#{path} isn't on main: #{name} was retired or never created",
        "retire" => "#{path} isn't on main: #{name} was already retired",
        "rebuild" => "#{path} isn't on main: #{name} was retired or never created",
        "services" => operation == :delete ? "#{path} isn't on main: nothing to delete" : "main already has these services for #{change.instance_name}: nothing to change",
        "access" => result == :absent ? "#{path} isn't on main: nothing to delete" : "main already has this access for #{change.instance_name}: nothing to change",
        "access_migrate" => "#{path} isn't as a migration expects on main (#{result}): its tenant's file is new, and its instances' files are there to delete",
        "tenant" => result == :unchanged ? "main already has these tenants: nothing to change" : "#{path} isn't on main",
        "access_control" => result == :absent ? "#{path} isn't on main: nothing to delete" : "main already has this Cloudflare Access for #{name}: nothing to change",
        "volume_add" => result == :unchanged ? "main already has this volume on #{name}: nothing to add" : "#{path} isn't on main: #{name} was retired or never created",
        "volume_attach" => result == :unchanged ? "main already has this volume on #{name}: nothing to attach" : "#{path} isn't on main: the volume or #{name} is gone",
        "volume_grow" => result == :unchanged ? "main already has #{change.volume_path} at this size: nothing to grow" : "#{path} isn't on main: the volume is gone",
        "volume_detach" => result == :unchanged ? "main already has #{change.volume_path} off #{name}: nothing to detach" : "#{path} isn't on main: #{name} was retired or never created",
        "volume_delete" => result == :unchanged ? "main no longer declares #{change.volume_path}: nothing to delete" : "#{path} isn't on main: the volume is gone"
      }.fetch(change.kind))
    end

    # The tenants' rules beside a service or an instance (SERVICE-REACH).
    def refuse_unexpected_rules!(target, result)
      return if %i[created updated].include?(result)

      raise Runs::Failure.new("refused", "main already has these rules for tenant #{target.tenant}: make the change again. Nothing was pushed")
    end

    # The instance's file and its tenant's rules as this change found them: another's may be new.
    def refuse_unexpected_rail_move!(target, result)
      return if result == :updated || result == :deleted || (result == :created && target.is_a?(Generated::TenantAccessFile))

      raise Runs::Failure.new("refused", "#{target.respond_to?(:path) ? target.path : target} isn't as the move expects on main (#{result}): nothing was pushed")
    end

    def refuse_unexpected_move!(change, operation, target, result)
      path = operation == :write ? target.path : target
      expected = if operation == :delete then :deleted
      elsif target.is_a?(Generated::AccessFile) then :updated
      else :created
      end
      return if result == expected

      raise Runs::Failure.new("refused", "#{path} isn't as the #{change.kind} expects on main (#{result}): nothing was pushed")
    end

    # A rename writes the instance's own files new, under its new name, and deletes the old ones; what else it writes is on
    # main already, and so is the instance's file when only its DNS name changes.
    def refuse_unexpected_rename!(change, operation, target, result)
      path = operation == :write ? target.path : target
      own = change.name_changes? && File.dirname(path) == Tenants::Roots.path(change.root) && [ Generated::Writer::PATH, Generated::ServicesFile::PATH, Generated::TunnelFile::PATH, Generated::AccessControlFile::PATH ]
        .any? { _1.match(path)&.[](:name) == change.instance_name }
      expected = if operation == :delete then :deleted
      else own ? :created : :updated
      end
      return if result == expected

      raise Runs::Failure.new("refused", "#{path} isn't as the rename expects on main (#{result}): nothing was pushed")
    end

    def rename_body(change)
      return "" unless change.kind == "rename"

      what = [ ("`#{change.renamed_from}` to `#{change.instance_name}`" if change.name_changes?), ("its DNS name `#{change.dns_from}` to `#{change.dns_to}`" if change.dns_changes?) ].compact.to_sentence
      "Renames #{what} (INSTANCE-RENAME), planned in #{change.roots.map { "`#{Tenants::Roots.path(_1)}`" }.join(', ')} under one approval. The instance is renamed in place and keeps running, with its address, volumes and " \
        "backups; its DNS record is replaced. Once merged, #{change.held_roots.map { "`#{Tenants::Roots.path(_1)}`" }.to_sentence} #{change.held_roots.one? ? 'is' : 'are'} held until nothing of it is left to do there.\n\n"
    end

    # What a move, its tidy change or its revert does, for the pull request (TENANT-MOVE, ADR 0023 point 5).
    def move_body(change)
      return "" unless ChangeRequest::MOVE_KINDS.include?(change.kind)

      paths = change.roots.map { "`#{Tenants::Roots.path(_1)}`" }
      case change.kind
      when "move"
        "Moves `#{change.instance_name}` from #{paths[1]} into #{paths[0]} across Terraform states (TENANT-MOVE, ADR 0023 point 5): planned in #{paths.join(', ')} " \
          "under one approval. Once merged, the three roots are held until the move is done: the target's plan imports the instance and its DNS record and moves its " \
          "network card, the source's only forgets it, the network project's moves its egress rules; then the instance restarts for its new address and its record follows.\n\n"
      when "tidy"
        whose = change.move_change_request_id ? "move ##{change.move_change_request_id}'s" : "the console's move by hand's (CONSOLE-MOVE-RUNBOOK)"
        "Deletes #{whose} import and removed files (TENANT-MOVE). Both plans show no changes.\n\n"
      else "Puts move ##{change.move_change_request_id}'s files back as they were before it (TENANT-MOVE): every plan shows no changes, and the target's state holds nothing of `#{change.instance_name}`.\n\n"
      end
    end

    def reach_body(change)
      return "" unless change.opens_reach?

      return "Also #{change.closes_reach? ? 'closes' : 'opens'} port #{PostgresUse::PORT} of `#{change.instance_name}` to #{change.reach_rules.map { "`#{_1['from']}`" }.to_sentence} (POSTGRES-LISTEN), in the network project, applied first under the same approval.\n\n" if change.reach_rules == change.use_openings

      rules = change.reach_rules.map { |rule| rule["alias"] ? "tenant `#{rule['tenant']}` to `#{rule['alias']}` on #{rule['ports']}/#{rule['protocol']}" : "tenant `#{rule['from']}` to `#{rule['vm']}`'s #{rule['port']} (#{rule['ports'].join(', ')}/#{rule['protocol']}) in tenant `#{rule['tenant']}`" }
      "Also allows #{rules.to_sentence} (SERVICE-REACH), in the network project, applied first under the same approval.\n\n"
    end

    def online_body(change)
      return "" unless change.online?

      said = change.online
      "Puts `#{said['instance']}` in tenant `#{said['tenant']}` online at `#{said['hostname']}` (ONLINE-ONE-CHANGE), #{said['sign_in'] ? 'with its sign-in applied before the hostname' : 'without a sign-in: anyone on the internet can open it'}.\n\n"
    end

    def pull_merge_words(change)
      if change.kind == "services" && change.tunnel?
        "The console merges this pull request only after Terraform's plan and Ansible's check of it are approved with a second factor, and applies main with Terraform, " \
          "then Ansible (FR-S.2, CLOUDFLARE-TUNNEL-SERVICE). The tunnel's credential stays in the root's state."
      elsif change.kind == "services"
        "The console merges this pull request only after Ansible's check of it is approved with a second factor, and applies main with Ansible (FR-S.2, P4-INSTALL)."
      else
        "The console merges this pull request only after its plan is approved with a second factor, and applies the merged commit on main (FR-S.2)."
      end
    end

    def pull_body(change)
      # No operator's address: pull requests and merge commits are permanent, and the repository may be public (R88-5).
      "Change ##{change.id}, requested in the Homelab Cloud console.\n\n" \
        "#{"Planned and applied in #{change.roots.map { "`#{Tenants::Roots.path(_1)}`" }.join(', then ')} (ADR 0021#{', ADR 0023' if change.writes_root?}).#{" The tenant's own root must plan no changes; its apply writes its first, empty state." if change.writes_root?}\n\n" if change.kind == 'tenant'}" \
        "#{move_body(change)}#{rename_body(change)}#{online_body(change)}#{reach_body(change)}" \
        "#{pull_merge_words(change)}\n\n" \
        "Generated files (FR-2.4):\n#{change.paths.map { "- `#{_1}`" }.join("\n")}"
    end
  end
end
