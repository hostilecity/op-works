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
        read_legacy_root(run, log, workspace, root) if Tenants::Roots.legacy?(run.root)
      end
    end

    private

    # What a legacy tenant's Delete card needs (LEGACY-TENANT-DELETE), since the web app has no checkout: its state's
    # managed resources, read under the root's lock with the state bucket's key alone and never logged, its folder's
    # files and the port groups its providers.tf passes, recorded with this run, whose summary is its last plan's. An
    # apply holding the lock now only skips the reading: the card keeps the last one, and Check again reads it later.
    def read_legacy_root(run, log, workspace, root)
      tenant = Tenant.current.find_by(key: run.root) or return
      resources = Runs::TerraformLock.hold(run.root) { state_resources(log, workspace, root, init: false) }
      tenant.update!(root_resources: resources.size, root_checked_at: Time.current, root_check_run: run, **root_contents(root))
      log.console("#{tenant.label}'s state holds #{resources.size} managed #{resources.one? ? 'resource' : 'resources'}.")
    rescue Runs::Failure => e
      raise unless e.reason == "locked"

      log.console("An apply holds #{tenant.root} now, so its state wasn't read for its Delete card this time.")
    end
  end
end
