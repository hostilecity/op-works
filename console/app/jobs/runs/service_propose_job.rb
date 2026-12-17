module Runs
  # Opens a services change's pull request and checks it (P4-INSTALL, FR-4.2, FR-S.2; ADR 0009): writes the instance's
  # services file on a new branch from main, pushes it, opens the pull request, then runs Ansible in check mode from that
  # branch against the instance, which changes nothing. The approval binds to the file's bytes (ServicesPlan). A role
  # that isn't installed yet often can't be checked past its first tasks, so a check that doesn't finish is shown, not
  # refused. For a change merged but not applied, it checks main instead ("Plan again"), as it does for Check and approve,
  # whose file is main's already (SERVICES-CHECK-APPROVE).
  class ServiceProposeJob < ProposeJob
    include AnsibleWork

    job_type "service_propose"
    NEEDED = %w[github vm_access].freeze
    parameter :tenant, :tenant
    parameter :change_request, :change_request, state: %w[proposing]
    validate_parameters { |values| { "change_request" => "is for another tenant" } unless ChangeRequest.find(values["change_request"]).root == values["tenant"] }
    limits_concurrency to: 1, key: ->(run_id) { Runs::ServiceProposeJob.ansible_key(run_id) }, duration: 4.hours # longer than its commands' timeouts together

    # One Ansible run per instance at a time, whichever job runs it.
    def self.ansible_key(run_id)
      run = Run.find(run_id)
      "ansible:#{ChangeRequest.find(run.parameters.fetch('change_request')).instance_name}"
    end

    def secrets_for(run) = failing_change(change_request(run), from: CHANGE_STATE) { super }

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "proposing") do
        recover_merge(change) if !change.merged? && change.pr_number
        next check_main(change, run, log) if change.merged? || change.checks_main?

        in_workspace(run) do |workspace|
          base = clone(log, workspace)
          repo = workspace.join("repo")
          git(log).run([ "git", "checkout", "-b", change.branch ], env: base_env(workspace), chdir: repo.to_s)
          write_files(change, repo, log)
          git(log).run([ "git", "add", "--", *change.paths ], env: base_env(workspace), chdir: repo.to_s)
          git(log).run([ "git", "commit", "-m", change.title, "-m", "Change ##{change.id}, from the Homelab Cloud console." ], env: committer_env(workspace), chdir: repo.to_s)
          head = rev_parse(log, workspace, "HEAD")
          git(log).run([ "git", "push", "origin", "HEAD:refs/heads/#{change.branch}" ], env: git_env(workspace), chdir: repo.to_s)
          pull = github.open_pull(branch: change.branch, title: change.title, body: pull_body(change))
          change.update!(pr_number: pull[:number])
          run.update_columns(commit_sha: head)

          plan = check(change, run, log, workspace)
          change.waiting_on!(plan_run: run, plan:, head_sha: head, base_sha: base)
          log.console("#{plan.summary} Waiting for approval: #{pull[:url]}")
        end
      end
    end

    private

    def check_main(change, run, log)
      in_workspace(run) do |workspace|
        main = clone(log, workspace)
        run.update_columns(commit_sha: main)
        plan = check(change, run, log, workspace)
        change.waiting_on!(plan_run: run, plan:, head_sha: main, base_sha: nil)
        log.console("#{plan.summary} #{change.checks_main? ? "Main's services file and Ansible roles, as they are now," : 'Main, with the change merged,'} waits for approval.")
      end
    end

    # The fleet agent's uninstall, checked too when the change removes it (FLEET-AGENT-SERVICE).
    def removal_summary(recap)
      return "The fleet agent's uninstall: its check didn't finish; read the log before approving." unless recap&.finished?

      "The fleet agent's uninstall checked: on apply, Ansible runs fleet-agent uninstall, then the worker retires its host in fleet-cmdb."
    end

    # Ansible's check of the clone's services file against the instance, and the plan the approval binds to.
    def check(change, run, log, workspace)
      path = workspace.join("repo", change.target_path)
      content = path.file? ? path.read : "" # main without the file, after a merge someone reverted
      host = ansible_host(log, workspace, change.root, change.instance_name)
      env = secret_env(log)
      removal = change.removes_agent? ? playbook(log, workspace, host, env, check: true, file: "fleet_agent_remove.yml") : nil
      recap = playbook(log, workspace, host, env, check: true)
      summary = check_summary(recap)
      summary = "#{summary} #{removal_summary(removal)}" if change.removes_agent?
      run.update_columns(summary:)
      ServicesPlan.for(content, ansible_tree(log, workspace), summary)
    end
  end
end
