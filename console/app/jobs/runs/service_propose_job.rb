module Runs
  # Opens a services change's pull request and checks it (P4-INSTALL, FR-4.2, FR-S.2; ADR 0009): writes the instance's
  # services file on a new branch from main, pushes it, opens the pull request, then runs Ansible in check mode from that
  # branch against the instance, which changes nothing. The approval binds to the file's bytes (ServicesPlan). A role
  # checks an instance that never had it to the end (ansible/tests/real_first_check.py), but a check that doesn't finish is
  # still shown, not refused. One that never got into the instance, or can't use sudo there, says nothing: it fails the change, with nothing
  # merged, and Plan again checks its pull request's head again (Runs::Reach). For a change merged but not applied, it checks main instead ("Plan again"), as it does for Check and approve,
  # whose file is main's already (SERVICES-CHECK-APPROVE).
  #
  # Cloudflare Tunnel's changes also write its tunnel file, and are planned with Terraform beside Ansible's check
  # (CLOUDFLARE-TUNNEL-SERVICE, Runs::TunnelWork). A new or changed route whose app has a certificate that cloudflared wouldn't take
  # refuses the change (TUNNEL-ORIGIN-CERT, Runs::OriginWork).
  class ServiceProposeJob < ProposeJob
    include AnsibleWork
    include TunnelWork
    include DataMove
    include OriginWork

    job_type "service_propose"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true # a move's check (Runs::DataMove)
    parameter :tenant, :tenant
    parameter :change_request, :change_request, state: %w[proposing]
    validate_parameters { |values| { "change_request" => "is for another tenant" } unless ChangeRequest.find(values["change_request"]).root == values["tenant"] }
    limits_concurrency to: 1, key: ->(run_id) { Runs::ServiceProposeJob.ansible_key(run_id) }, duration: 4.hours # longer than its commands' timeouts together

    # One Ansible run per instance at a time, whichever job runs it.
    def self.ansible_key(run_id)
      run = Run.find(run_id)
      "ansible:#{ChangeRequest.find(run.parameters.fetch('change_request')).instance_name}"
    end

    def secrets_for(run) = failing_change(change_request(run), from: CHANGE_STATE) { reach_secrets(change_request(run), super.merge(cloudflare_secrets(change_request(run).root, change_request(run).instance_name))) }

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "proposing") do
        next replan_head(change, run, log) if change.replan_head_sha && !change.merged?

        recover_merge(change) if !change.merged? && change.pr_number
        next check_main(change, run, log) if change.merged? || change.checks_main?

        refuse_console_restart!(change, change.files.first.dig("services", "services").to_h)
        in_workspace(run) do |workspace|
          base = clone(log, workspace)
          repo = workspace.join("repo")
          look_at_records!(change, workspace, log) if change.tunnel_values
          refuse_lost_aliases!(change, log, nothing: "nothing was pushed")
          git(log).run([ "git", "checkout", "-b", change.branch ], env: base_env(workspace), chdir: repo.to_s)
          before = main_file(change, repo) # before the change writes over it
          refuse_console_restart!(change, change.files.first.dig("services", "services").to_h, before: YAML.safe_load(before) || {})
          routes_before(change, nil)&.then { tunnel_values!(change, "routes_before" => _1) } if change.tunnel_values # for a later try, once main has the change
          written = write_files(change, repo, log)
          locked = change.tunnel_values ? lock_providers!(change, workspace, log) : []
          git(log).run([ "git", "add", "--", *paths_written(change, written), *locked ], env: base_env(workspace), chdir: repo.to_s)
          git(log).run([ "git", "commit", "-m", change.title, "-m", "Change ##{change.id}, from the Homelab Cloud console." ], env: committer_env(workspace), chdir: repo.to_s)
          head = rev_parse(log, workspace, "HEAD")
          remote_git(log, workspace, [ "git", "push", "origin", "HEAD:refs/heads/#{change.branch}" ], chdir: repo.to_s, push: true)
          pull = github.open_pull(branch: change.branch, title: change.title, body: pull_body(change))
          change.update!(pr_number: pull[:number])
          run.update_columns(commit_sha: head)

          plan = replannable(change, head) { check(change, run, log, workspace) }
          waits_for_approval!(change, run, plan, head_sha: head, base_sha: base, workspace:, **head_facts(change, workspace, before))
          log.console("#{plan.summary} Waiting for approval: #{pull[:url]}")
        end
      end
    end

    private

    def main_file(change, repo)
      file = repo.join(change.target_path)
      @main_before = file.file? ? file.read : ""
    end

    def plan_head(change, run, log, workspace)
      look_again!(change)
      check(change, run, log, workspace)
    end

    def head_facts(change, workspace, before) = { terraform: with_sign_in(change, @terraform, @sign_in), services: services_facts(change, workspace, before, @recaps) }

    # One of the change's checks, refused when it never got into the instance.
    def checked(change, log, workspace, host, env, **options)
      playbook(log, workspace, host, env, check: true, **options).tap { refuse_unreached!(change.instance_name, plan_again: true) }
    end

    def check_main(change, run, log)
      in_workspace(run) do |workspace|
        main = clone(log, workspace)
        run.update_columns(commit_sha: main)
        look_again!(change)
        plan = on_main { check(change, run, log, workspace) }
        waits_for_approval!(change, run, plan, head_sha: main, base_sha: nil, workspace:, terraform: with_sign_in(change, @terraform, @sign_in), services: services_facts(change, workspace, nil, @recaps))
        log.console("#{plan.summary} #{change.checks_main? ? "Main's services file and Ansible roles, as they are now," : 'Main, with the change merged,'} waits for approval.")
      end
    end

    # The fleet agent's uninstall, checked too when the change removes it (FLEET-AGENT-SERVICE); Cloudflare Tunnel's
    # (CLOUDFLARE-TUNNEL-SERVICE).
    def removal_summary(recap, tunnel: false, runner: false)
      what = if tunnel then "Cloudflare Tunnel's removal" elsif runner then "The GitHub runner's removal" else "The fleet agent's uninstall" end
      return "#{what}: its check didn't finish; read the log before approving." unless recap&.finished?
      return "#{what} checked: on apply, Ansible stops cloudflared, then Terraform destroys the tunnel." if tunnel
      return "#{what} checked: on apply, each runner is deregistered from GitHub after its running job, then removed." if runner

      "#{what} checked: on apply, Ansible runs fleet-agent uninstall, then the worker retires its host in fleet-cmdb."
    end

    # Ansible's check of the clone's services file against the instance, and the plan the approval binds to: with the
    # root's Terraform plan first for a tunnel's change.
    def check(change, run, log, workspace)
      path = workspace.join("repo", change.target_path)
      content = path.file? ? path.read : "" # main without the file, after a merge someone reverted
      refuse_console_restart!(change, YAML.safe_load(content) || {})
      refuse_off_main!(change, workspace, content)
      refuse_unsigned_routes!(workspace, content, change)
      rules = reach_plan(change, log, workspace)
      @sign_in = sign_in_plan(change, log, workspace)
      terraform = @terraform = change.tunnel? ? tunnel_terraform(change, log, workspace) : nil
      host = ansible_host(log, workspace, change.root, change.instance_name)
      @nothing_listed = nothing_listed?(content)
      if change.moves_data?
        @recaps = [ check_move!(change, log, workspace, host) ]
        return ServicesPlan.for(content, ansible_tree(log, workspace), @move_summary).tap { run.update_columns(summary: _1.summary) }
      end

      origins = check_origins!(change, log, workspace, host, content)
      env = secret_env(log)
      removal = change.removes_agent? ? checked(change, log, workspace, host, env, file: "fleet_agent_remove.yml") : nil
      tunnel_removal = change.removes_tunnel? ? checked(change, log, workspace, host, env, file: "cloudflare_tunnel_remove.yml") : nil
      runner_removal = change.removes_runner? ? checked(change, log, workspace, host, env, file: "github_runner_remove.yml") : nil
      recap = checked(change, log, workspace, host, env)
      # Every check that ran, nil for one with no result.
      @recaps = []
      @recaps << removal if change.removes_agent?
      @recaps << tunnel_removal if change.removes_tunnel?
      @recaps << runner_removal if change.removes_runner?
      @recaps << recap
      summary = check_summary(recap)
      summary = "#{summary} #{removal_summary(removal)}" if change.removes_agent?
      summary = "#{summary} #{removal_summary(tunnel_removal, tunnel: true)}" if change.removes_tunnel?
      summary = "#{summary} #{removal_summary(runner_removal, runner: true)}" if change.removes_runner?
      summary = "#{summary} #{origins}" if origins
      services = ServicesPlan.for(content, ansible_tree(log, workspace), summary)
      plan = terraform ? TunnelPlan.for(services, terraform) : services
      plan = BoundPlan.for(@sign_in, plan, name: "Sign-in") if @sign_in
      plan = BoundPlan.for(rules, plan) if rules
      run.update_columns(summary: plan.summary)
      plan
    end
  end
end
