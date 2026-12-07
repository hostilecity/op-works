module Runs
  # Applies an approved services change (P4-INSTALL, FR-4.2, FR-S.2; ADR 0009): merges its pull request once Infra CI
  # passed on the approved head (ApplyJob#merge!), then runs Ansible from main against the instance, but only if main's
  # services file is the one approved, byte for byte. Otherwise the new file waits for a new approval and nothing is
  # applied. Afterwards a plan of the project records the new services, and a check shows where the instance stands.
  class ServiceApplyJob < ApplyJob
    include AnsibleWork

    job_type "service_apply"
    NEEDED = %w[github vm_access].freeze
    parameter :project, :project
    parameter :change_request, :change_request, state: %w[applying]
    validate_parameters { |values| { "change_request" => "is for another project" } unless ChangeRequest.find(values["change_request"]).project == values["project"] }
    limits_concurrency to: 1, key: ->(run_id) { Runs::ServiceProposeJob.ansible_key(run_id) }, duration: 2.hours

    def secrets_for(run) = failing_change(change_request(run), from: CHANGE_STATE) { super }

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        merge!(change, log) unless change.merged?
        in_workspace(run) do |workspace|
          main = clone(log, workspace)
          run.update_columns(commit_sha: main)
          file = workspace.join("repo", change.target_path)
          content = file.file? ? file.read : ""
          plan = ServicesPlan.for(content, "Main's #{change.target_path} isn't the file that was approved.")
          if plan.fingerprint != change.approved_plan_hash
            change.waiting_on!(plan_run: run, plan:, head_sha: main, base_sha: nil)
            raise Runs::Failure.new("needs_approval", "main's services file isn't the one approved: nothing was applied, and it waits for approval again")
          end

          host = ansible_host(log, workspace, change.project, change.instance_name)
          recap = playbook(log, workspace, host, secret_env(log), check: false)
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

    # The project's plan records the new services; a check then shows the instance in sync. Neither can undo the apply,
    # so a failure to start them is only logged.
    def follow_up(change, log)
      Runs.refresh_plans!(projects: [ change.project ], actor: Audit::SYSTEM)
      Runs.check_services!(project: change.project, name: change.instance_name, actor: Audit::SYSTEM)
    rescue StandardError => e
      log.console("Couldn't start the plan and check that follow an apply (#{e.class.name.demodulize}); Refresh on Instances, and Check now, start them.")
    end
  end
end
