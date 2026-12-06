module Runs
  # Applies an approved change (P2-APPROVE-APPLY, FR-S.2, ADR 0001). Merges its pull request if Infra CI passed and its
  # head is the approved commit, then plans the merged commit on main and applies only when main didn't move under it
  # and the plan's fingerprint is the approved one. Otherwise the new plan waits for a new approval and nothing is
  # applied. One apply at a time per project's Terraform root: Solid Queue's concurrency limit queues the others, and
  # Terraform's state lock is the backstop (FR-S.1).
  class ApplyJob < RunJob
    include TerraformWork
    include ChangeRequestWork

    job_type "apply"
    CHANGE_STATE = "applying"
    parameter :change_request, :change_request, state: %w[applying]
    # Longer than any apply can run (its commands' timeouts together), so the limit never lapses mid-apply.
    limits_concurrency to: 1, key: ->(run_id) { "apply:#{Run.find(run_id).project}" }, duration: 8.hours

    HISTORY = 50 # commits cloned: enough to read the merge commit's parent

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        merged_now = merge!(change, log) unless change.merged?
        # The version file creates or changes no VM: merging it is the whole change, so nothing is planned or applied, and
        # nothing else on main is carried along (FR-1.5, review R106-2).
        next settle_agent_version(change, log) if change.kind == "agent_version"

        in_workspace(run) do |workspace|
          main = clone(log, workspace, depth: HISTORY)
          run.update_columns(commit_sha: main)
          moved = moved(change, merged_now, main, log, workspace)
          root = project_root(workspace, change.project)
          refuse_bound_values!(workspace, root)
          plan = terraform_plan(log, workspace, root, lock: true)
          refuse_protected!(plan, change.project)
          refuse_unexpected_plan!(plan, change)
          run.update_columns(summary: plan.summary)

          if moved || plan.fingerprint != change.approved_plan_hash
            change.waiting_on!(plan_run: run, plan:, head_sha: main, base_sha: nil)
            reason = moved ? "main moved after the approved plan" : "the merged commit's plan isn't the approved one"
            raise Runs::Failure.new("needs_approval", "#{reason}: nothing was applied, and the new plan waits for approval")
          end

          terraform_apply(log, workspace, root)
          change.update!(state: "applied", guest_grows_disk: grows_disk?(change, workspace))
          change.forget_token! # the VM has it now, in its user data
          log.console("Applied #{main[0, 7]}.")
        end
      end
      refresh(change, log) unless change.kind == "agent_version"
      retire_fleet_host(change, run, log)
    end

    private

    def settle_agent_version(change, log)
      change.update!(state: "applied")
      log.console("Merged: VMs requested and images built from now on use fleet agent #{change.agent_version}. Nothing to apply: no VM changes.")
    end

    # Whether a requested VM boots with cloud-init's grow-root timer, which grows a bigger disk in the guest by itself:
    # whether main's template, which it was created from, has it (review R91-4). Later template changes don't reach it.
    GROW_ROOT_TEMPLATE = "repo/tf-config/modules/cloud-init/templates/cloud-init-userdata.yaml.tftpl".freeze

    def grows_disk?(change, workspace)
      template = workspace.join(GROW_ROOT_TEMPLATE)
      change.kind == "request" && template.file? && template.read.include?("grow-root.timer")
    end

    # Merges the approved head, once Infra CI passed on it. Returns the merge commit.
    def merge!(change, log)
      case (checks = github.checks(change.approved_head_sha, branch: change.branch))
      when :passed then nil
      when :pending then refuse_unmerged!(change, "Infra CI is still running on the pull request: approve again once it has passed")
      else
        names = checks[1].first(3).to_sentence
        if checks[2] == :cancelled
          refuse_unmerged!(change, "#{names} was cancelled on the pull request: re-run it in GitHub, then approve again (nothing was merged)")
        else
          refuse_unmerged!(change, "Infra CI failed on the pull request (#{names}): nothing was merged")
        end
      end
      merge = begin
        github.merge(change.pr_number, sha: change.approved_head_sha, title: "#{change.title} (change ##{change.id})")
      rescue Integrations::Github::HeadMoved
        raise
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
      Runs.refresh_plans!(projects: [ change.project ], actor: Audit::SYSTEM)
    rescue StandardError => e
      log.console("Couldn't start a plan to refresh the instances (#{e.class.name.demodulize}); Refresh on Instances starts one.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # A retire's host in fleet-cmdb, now that the VM is gone (ADR 0015): its own run, so fleet-cmdb being down or refusing
    # never touches the applied change. A failure to start it is only logged; the change's page offers it again.
    def retire_fleet_host(change, run, log)
      return unless change.kind == "retire"

      log.console("Retiring #{change.instance_name}'s host in fleet-cmdb in a run of its own.") if change.retire_fleet_host!(actor: run.starter)
    rescue StandardError => e
      log.console("Couldn't start retiring the host in fleet-cmdb (#{e.class.name.demodulize}); the change's page offers it again.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # The approval stands for nothing unmerged: the change waits again with the same plan.
    def refuse_unmerged!(change, message)
      change.update!(state: "waiting_for_approval", approved_plan_hash: nil, approved_head_sha: nil, approved_base_sha: nil, approved_by_label: nil, approved_at: nil)
      raise Runs::Failure.new("refused", message)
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
