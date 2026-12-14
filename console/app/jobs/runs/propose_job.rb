module Runs
  # Opens a change's pull request and plans it (P2-APPROVE-APPLY, FR-S.2, FR-2.4): writes the generated files on a new
  # branch from main (Generated::Writer refuses anything else), pushes it, opens the pull request, and plans its head.
  # Read-only on infrastructure. The change then waits for approval with this run's plan: of each root it applies, for a
  # tenant's first change (the host root and the network project, ADR 0021). For a change merged but not
  # applied (its apply failed after the merge), it plans main instead, which already holds the change ("Plan again").
  class ProposeJob < RunJob
    include TerraformWork
    include ChangeRequestWork

    job_type "propose"
    CHANGE_STATE = "proposing"
    parameter :change_request, :change_request, state: %w[proposing]
    limits_concurrency to: 1, key: ->(run_id) { "plan:#{Tenants::Roots.path(Run.find(run_id).root)}" }, duration: 2.hours

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "proposing") do
        recover_merge(change) if !change.merged? && change.pr_number
        next plan_main(change, run, log) if change.merged?

        refuse_static!(change, log) if change.kind == "move"

        in_workspace(run) do |workspace|
          base = clone(log, workspace)
          repo = workspace.join("repo")
          refuse_root_folder!(change, repo)
          refuse_lookup_gone!(change, repo)
          check_tenant_removable!(change, workspace, log)
          git(log).run([ "git", "checkout", "-b", change.branch ], env: base_env(workspace), chdir: repo.to_s)
          write_files(change, repo, log)
          git(log).run([ "git", "add", "--", *change.paths ], env: base_env(workspace), chdir: repo.to_s)
          git(log).run([ "git", "commit", "-m", change.title, "-m", "Change ##{change.id}, from the Homelab Cloud console." ], env: committer_env(workspace), chdir: repo.to_s)
          head = rev_parse(log, workspace, "HEAD")
          git(log).run([ "git", "push", "origin", "HEAD:refs/heads/#{change.branch}" ], env: git_env(workspace), chdir: repo.to_s)
          pull = github.open_pull(branch: change.branch, title: change.title, body: pull_body(change))
          change.update!(pr_number: pull[:number])
          run.update_columns(commit_sha: head)

          plan = plan_change(log, workspace, change)
          run.update_columns(summary: plan.summary)
          change.waiting_on!(plan_run: run, plan:, head_sha: head, base_sha: base)
          log.console("#{plan.summary} Waiting for approval: #{pull[:url]}")
        end
      end
    end

    private

    # Plan again for a change whose apply stopped around the merge: GitHub says whether it was merged at the approved head
    # (review R88-2). If it wasn't, there is nothing to plan again: a new request is needed.
    def recover_merge(change)
      merge = change.approved_head_sha && github.merged_commit(change.pr_number, head: change.approved_head_sha)
      raise Runs::Failure.new("refused", "pull request ##{change.pr_number} wasn't merged: close it on GitHub and make a new request") unless merge

      change.merged!(merge)
    end

    def plan_main(change, run, log)
      in_workspace(run) do |workspace|
        main = clone(log, workspace)
        run.update_columns(commit_sha: main)
        plan = plan_change(log, workspace, change)
        run.update_columns(summary: plan.summary)
        change.waiting_on!(plan_run: run, plan:, head_sha: main, base_sha: nil)
        log.console("#{plan.summary} Main, with the change merged, waits for approval.")
      end
    end

    # A moving VM must take its address from DHCP (review of ACCESS-SEGMENTS part 3): a static one keeps its old /24
    # address on the tenant's VLAN, and the move stops waiting for a tenant address. Refused when its guest tools say
    # it's static; only a warning when they don't say, or vSphere can't be read (the plan reads it next).
    def refuse_static!(change, log)
      name = change.instance_name
      guest = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! || raise(Runs::Ended) })
      case guest.dhcp(name)
      when false
        raise Runs::Failure.new("refused", "#{name}'s guest tools report a static IPv4 address: set its network to DHCP first, or it keeps its legacy address after the move")
      when nil then log.console("#{name}'s guest tools don't say whether it uses DHCP: make sure it does, or the move stops waiting for its tenant address.")
      end
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      log.console("Couldn't ask vSphere whether #{name} uses DHCP (#{log.mask(e.message)}): make sure it does before approving.")
    end

    # A tenant's root folder on main already (TENANT-CREATE's edge case: left by hand, or by an earlier change): the
    # console never writes into a folder it didn't make, so the change is refused, naming it.
    def refuse_root_folder!(change, repo)
      return unless change.writes_root?

      folder = Tenants::Roots.path(change.tenant_key)
      return unless repo.join(folder).exist? || repo.join(folder).symlink?

      again = change.tenant_step == "root" ? "Write its root again" : "create the tenant again"
      raise Runs::Failure.new("refused", "#{folder}/ is already on main: remove it in a reviewed pull request first, then #{again}")
    end

    # An in-place move (ADR 0021 section 4) writes network tenant in its legacy root, which works only while that root's
    # providers.tf still passes the tenant its port group (ADR 0023 point 1's exception). The web app has no checkout, so
    # MoveRequest#lookup_kept? judges by the VMs already there; main's file decides, here, before anything is pushed.
    def refuse_lookup_gone!(change, repo)
      return unless change.kind == "move" && Tenants::Roots.legacy?(change.root)

      tenant = Tenant.by_key(change.root)&.network_tenant
      file = repo.join(Tenants::Roots.path(change.root), "providers.tf")
      return if tenant && file.file? && Tenants::Roots.passes_port_group?(file.read, tenant.name)

      raise Runs::Failure.new("refused", "#{Tenants::Roots.path(change.root)}/providers.tf on main passes no tenant's port group (TENANT-CREATE's hand edit), " \
                                         "so #{change.instance_name} can't move in place: it moves into a new tenant with TENANT-MOVE")
    end

    def write_files(change, repo, log)
      writer = Generated::Writer.new(repo)
      change.file_operations.each do |operation, target|
        result = operation == :write ? writer.write(target) : writer.delete(target)
        refuse_unexpected!(change, operation, target, result) unless root_file_expected?(change, operation, target, result)
        log.console("#{result.to_s.humanize} #{operation == :write ? target.path : target}")
      end
    rescue Generated::Refused => e
      log.console(e.diff) if e.diff
      raise Runs::Failure.new("refused", e.message)
    end

    # What each kind of change must find on main: a requested VM is new, so its file isn't there yet (review R89-6); a
    # resize changes a VM that exists, so its file is; a retire removes a file that is. Anything else would create or
    # destroy a VM the operator didn't ask for (P2-RESIZE-RETIRE).
    # A services change writes an instance's services file, new or changed (P4-INSTALL).
    EXPECTED = { "request" => [ :created ], "resize" => [ :updated ], "retire" => [ :deleted ], "agent_version" => [ :updated ],
                 "services" => %i[created updated], "access" => %i[created updated deleted], "tenant" => [ :updated ], "move" => [ :updated ] }.freeze

    # A tenant's root files (TENANT-CREATE): written new by change 1 or Write its root, deleted by its deletion's last
    # change. Raises when a root file isn't as its step expects; true when the result is the expected one; false for the
    # tenants file, which EXPECTED checks.
    def root_file_expected?(change, operation, target, result)
      root_file = operation == :write ? target.is_a?(Generated::TenantRoot::File) : Generated::TenantRoot::PATH.match?(target.to_s)
      return false unless change.kind == "tenant" && root_file
      return true if result == (operation == :write ? :created : :deleted)

      # A write never finds its file: refuse_root_folder! refused a root folder already on main. A delete may not.
      raise Runs::Failure.new("refused", "#{operation == :write ? target.path : target} isn't as the #{change.tenant_step} step expects on main (#{result}): nothing was pushed")
    end

    def refuse_unexpected!(change, operation, target, result)
      return if EXPECTED.fetch(change.kind).include?(result)

      path = operation == :write ? target.path : target
      name = change.instance_name
      raise Runs::Failure.new("refused", {
        "request" => "#{path} is already on main: #{name} exists or was requested before",
        "resize" => result == :unchanged ? "#{path} already has this size on main: nothing to resize" : "#{path} isn't on main: #{name} was retired or never created",
        "retire" => "#{path} isn't on main: #{name} was already retired",
        "agent_version" => result == :unchanged ? "main already sets fleet agent #{change.agent_version}: nothing to change" : "#{path} isn't on main",
        "services" => "main already has these services for #{change.instance_name}: nothing to change",
        "access" => result == :absent ? "#{path} isn't on main: nothing to delete" : "main already has this access for #{change.instance_name}: nothing to change",
        "tenant" => result == :unchanged ? "main already has these tenants: nothing to change" : "#{path} isn't on main",
        "move" => result == :unchanged ? "#{path} already puts #{name} in its tenant on main: nothing to move" : "#{path} isn't on main: #{name} was retired"
      }.fetch(change.kind))
    end

    def pull_body(change)
      # No operator's address: pull requests and merge commits are permanent, and the repository may be public (R88-5).
      "Change ##{change.id}, requested in the Homelab Cloud console.\n\n" \
        "#{"Planned and applied in #{change.roots.map { "`#{Tenants::Roots.path(_1)}`" }.join(', then ')} (ADR 0021#{', ADR 0023' if change.writes_root?}).#{" The tenant's own root must plan no changes; its apply writes its first, empty state." if change.writes_root?}\n\n" if change.kind == 'tenant'}" \
        "#{change.kind == 'services' ? "The console merges this pull request only after Ansible's check of it is approved with a second factor, and applies main with Ansible (FR-S.2, P4-INSTALL)." : 'The console merges this pull request only after its plan is approved with a second factor, and applies the merged commit on main (FR-S.2).'}\n\n" \
        "Generated files (FR-2.4):\n#{change.paths.map { "- `#{_1}`" }.join("\n")}"
    end
  end
end
