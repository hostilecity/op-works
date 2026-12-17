module Runs
  # Applies an approved services change (P4-INSTALL, FR-4.2, FR-S.2; ADR 0009): merges its pull request once Infra CI
  # passed on the approved head (ApplyJob#merge!), then runs Ansible from main against the instance, but only if main's
  # services file and ansible/ tree are the ones approved (ServicesPlan). Otherwise a new approval is needed and nothing
  # is applied. Afterwards a plan of its tenant's root records the new services, and a check shows where the instance stands.
  # Check and approve's change (SERVICES-CHECK-APPROVE) has no pull request: nothing is merged, and main is applied the same way.
  class ServiceApplyJob < ApplyJob
    include AnsibleWork

    job_type "service_apply"
    NEEDED = %w[github vm_access].freeze
    parameter :tenant, :tenant
    parameter :change_request, :change_request, state: %w[applying]
    validate_parameters { |values| { "change_request" => "is for another tenant" } unless ChangeRequest.find(values["change_request"]).root == values["tenant"] }
    limits_concurrency to: 1, key: ->(run_id) { Runs::ServiceProposeJob.ansible_key(run_id) }, duration: 8.hours # longer than its commands' timeouts together

    def secrets_for(run) = failing_change(change_request(run), from: CHANGE_STATE) { super }

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        await_checks!(change, run, log)
        merge!(change, log) unless change.merged? || change.checks_main?
        in_workspace(run) do |workspace|
          main = clone(log, workspace)
          run.update_columns(commit_sha: main)
          file = workspace.join("repo", change.target_path)
          content = file.file? ? file.read : ""
          tree = ansible_tree(log, workspace)
          host = ansible_host(log, workspace, change.root, change.instance_name)
          env = secret_env(log)
          if ServicesPlan.for(content, tree, nil).fingerprint != change.approved_plan_hash
            # Checked again first, so what waits for approval is a check of main as it is now.
            plan = ServicesPlan.for(content, tree, "Main changed since the approved check. #{check_summary(playbook(log, workspace, host, env, check: true))}")
            run.update_columns(summary: plan.summary)
            change.waiting_on!(plan_run: run, plan:, head_sha: main, base_sha: nil)
            raise Runs::Failure.new("needs_approval", "main's services file or Ansible roles aren't the ones approved: nothing was applied, and a new check waits for approval")
          end

          recap = playbook(log, workspace, host, env, check: false)
          unless recap&.finished?
            raise Runs::Failure.new("exit_status", "Ansible didn't finish on #{change.instance_name} (#{recap ? "#{recap.unreachable} unreachable, #{recap.failed} failed" : 'no recap'})")
          end

          change.update!(state: "applied")
          run.update_columns(summary: "Applied: #{recap.changed} tasks changed.")
          log.console("Applied #{main[0, 7]} to #{change.instance_name}: #{recap.changed} tasks changed.")
        end
      end
      follow_up(change, log)
    end

    private

    # The root's plan records the new services; a check then shows the instance in sync. Neither can undo the apply,
    # so a failure to start them is only logged.
    def follow_up(change, log)
      Runs.refresh_plans!(roots: [ change.root ], actor: Audit::SYSTEM)
      Runs.check_services!(tenant: change.root, name: change.instance_name, actor: Audit::SYSTEM)
    rescue StandardError => e
      log.console("Couldn't start the plan and check that follow an apply (#{e.class.name.demodulize}); Refresh on Instances, and Check now, start them.")
    end
  end
end
