module Runs
  # terraform plan of one root (a tenant's, or a system root), from main (P1-IMPORT, FR-1.2). Read-only: a plan changes nothing. It refreshes
  # state from vSphere and Cloudflare, so its JSON says what each VM really is; the worker records that on the root's
  # instances (Instance) and keeps the plan's summary on the run. The network project's plan reads OPNsense instead (ADR
  # 0016). Credentials and the clone: Runs::TerraformWork.
  class PlanJob < RunJob
    include TerraformWork

    job_type "plan"
    parameter :root, :root

    # Longer than a plan can take: git's two steps and Terraform's three, at their timeouts (review R76-6).
    # By the root's path, so a new and a legacy tenant of one name never share a key (TENANT-RENAME).
    limits_concurrency to: 1, key: ->(run_id) { "plan:#{Tenants::Roots.path(Run.find(run_id).root)}" }, duration: 2.hours

    def execute(run, log)
      in_workspace(run) do |workspace|
        commit = clone(log, workspace)
        version_file = workspace.join("repo", Generated::AgentVersionFile::PATH)
        # The fleet agent version on main as this plan found it: what Settings, Fleet agent shows (FR-1.5).
        run.update_columns(commit_sha: commit, agent_version: version_file.file? ? Generated::AgentVersionFile.read(version_file.read) : nil)
        root = root_dir(workspace, run.root)
        refuse_bound_values!(workspace, root)
        plan = terraform_plan(log, workspace, root)
        # The network project has OPNsense's rules and the host root tenants' port groups; neither has VMs (ADR 0016, 0021).
        unless Tenants::Roots.without_vms?(run.root)
          Runs::InstanceSync.new(run:, tenant: run.root, plan:, now: Time.current, repo: workspace.join("repo")).call
          # What main says about the tenant's services, for the web app, which has no checkout (P4-INSTALL).
          Runs::ServicesSync.new(repo: workspace.join("repo"), tenant: run.root, names: plan.instances.map(&:name), commit_sha: commit, log:).call
        end
        run.update_columns(summary: plan.summary)
        log.console(plan.summary)
      end
    end
  end
end
