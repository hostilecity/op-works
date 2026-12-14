module Runs
  # Applies an approved change (P2-APPROVE-APPLY, FR-S.2, ADR 0001). Merges its pull request if Infra CI passed and its
  # head is the approved commit, then plans the merged commit on main and applies only when main didn't move under it
  # and the plan's fingerprint is the approved one. Otherwise the new plan waits for a new approval and nothing is
  # applied. One apply at a time per Terraform root: Solid Queue's concurrency limit queues the others, the
  # apply holds each root's TerraformLock, and Terraform's state lock is the backstop (FR-S.1).
  #
  # A tenant's first change spans two roots (ADR 0021 section 5): both are planned, their combined fingerprint must be
  # the approved one, and the host root is applied before the network project, holding both roots' locks. Its run is
  # the network project's, so its concurrency limit is the network project's; only tenant changes apply the host root.
  # Then the worker assigns the tenant's interface in a run of its own (Runs::TenantAssignJob). A tenant's second change
  # applied, the tenant is ready. Since TENANT-CREATE, change 1 also applies the tenant's own root, first, under its lock
  # too: its plan shows no changes, so its apply only writes the root's first, empty state (ChangeRequest#roots says why
  # first); then the root is written (Tenant#root_written!). Write its root applies that root alone.
  #
  # A move (ADR 0021 section 4) goes on after its apply, in the same run: the guest is restarted so it asks the tenant's
  # DHCP for an address, the worker waits for one on the tenant's /28, then plans main again and applies only the VM's
  # DNS record, which modules/vm writes from the address at apply time. Anything else in that plan stops the run: the
  # change is merged, and Plan again shows it for approval.
  class ApplyJob < RunJob
    include TerraformWork
    include ChangeRequestWork

    job_type "apply"
    CHANGE_STATE = "applying"
    parameter :change_request, :change_request, state: %w[applying]
    # Longer than any apply can run (its commands' timeouts together), so the limit never lapses mid-apply.
    limits_concurrency to: 1, key: ->(run_id) { "apply:#{Tenants::Roots.path(Run.find(run_id).root)}" }, duration: 8.hours

    HISTORY = 50 # commits cloned: enough to read the merge commit's parent
    # How long a moving VM has to come back with an address on its tenant's /28, and how often the worker looks.
    MOVE_TIMEOUT = 15.minutes
    MOVE_POLL = 10.seconds

    def execute(run, log)
      change = change_request(run)
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        recheck_removable!(change, run, log)
        merged_now = merge!(change, log) unless change.merged?
        # The version file creates or changes no VM: merging it is the whole change, so nothing is planned or applied, and
        # nothing else on main is carried along (FR-1.5, review R106-2).
        next settle_agent_version(change, log) if change.kind == "agent_version"

        in_workspace(run) do |workspace|
          main = clone(log, workspace, depth: HISTORY)
          run.update_columns(commit_sha: main)
          moved = moved(change, merged_now, main, log, workspace)
          plan = plan_change(log, workspace, change, lock: true)
          run.update_columns(summary: plan.summary)

          if moved || plan.fingerprint != change.approved_plan_hash
            change.waiting_on!(plan_run: run, plan:, head_sha: main, base_sha: nil)
            reason = moved ? "main moved after the approved plan" : "the merged commit's plan isn't the approved one"
            raise Runs::Failure.new("needs_approval", "#{reason}: nothing was applied, and the new plan waits for approval")
          end

          apply_roots(log, workspace, change.roots)
          finish_move_or_refresh(change, workspace, log) if change.kind == "move"
          change.update!(state: "applied", guest_grows_disk: grows_disk?(change, workspace))
          guest_grows_disk_on_instance(change)
          change.forget_token! # the VM has it now, in its user data
          log.console("Applied #{main[0, 7]}.")
        end
      end
      refresh(change, log) unless %w[agent_version tenant].include?(change.kind)
      retire_fleet_host(change, run, log)
      tenant_next(change, run, log)
      access_follows(change, run, log)
      tenant_egress_lost(change, log)
    end

    private

    # A tenant deletion's last change, before its merge deletes the root's files: the propose run's checks again, on main
    # as it is now (ChangeRequestWork#check_tenant_removable!), since the tenant's root may have changed by hand since.
    # Refused, nothing is merged and the change waits again, to be rejected or approved once the root is empty.
    def recheck_removable!(change, run, log)
      return unless change.kind == "tenant" && change.tenant_step == "remove" && !change.merged?

      in_workspace(run) do |workspace|
        clone(log, workspace)
        check_tenant_removable!(change, workspace, log)
      end
    rescue Runs::Failure => e
      refuse_unmerged!(change, e.message)
    end

    # Applies each root's saved plan in order, holding every root's lock from before the first apply to after the last,
    # so no other apply lands in between.
    def apply_roots(log, workspace, keys, held = [])
      return roots_applied(log, workspace, held) if keys.empty?

      Runs::TerraformLock.hold(keys.first) { apply_roots(log, workspace, keys.drop(1), held + [ keys.first ]) }
    end

    def roots_applied(log, _workspace, keys)
      keys.each do |key|
        dir = @root_workspaces.fetch(key)
        terraform_apply(log, dir, root_dir(dir, key))
        log.console("Applied #{Tenants::Roots.path(key)}.") if keys.size > 1
      end
    end

    # Restarts the moved VM's guest, waits for its tenant address and applies its DNS record. Raises Runs::Failure, with
    # the change merged and applied in part, so Plan again picks it up, and starts a plan to refresh the instances, since
    # the VM's network card has moved. A move that finishes is refreshed once it is marked applied, like any change.
    def finish_move(change, workspace, log)
      name = change.instance_name
      tenant = Tenant.by_key(change.root)&.network_tenant
      raise Runs::Failure.new("error", "#{Tenants::Roots.label(change.root)} has no ready tenant's network any more: #{name}'s network card moved, but nothing else was done") unless tenant&.ready?

      guest = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! || raise(Runs::Ended) })
      before = Instance.current.find_by(tenant: change.root, name:)&.ipv4
      address = moved_address(guest, name, tenant)
      address ||= begin
        restart(guest, name, log)
        wait_for_address(guest, name, tenant, log)
      end
      log.console("#{name} has #{address} on tenant #{tenant.name}'s #{tenant.cidr}.")
      dns(change, workspace, log, name)
      log.console("Update anything that still holds #{before || "#{name}'s old address"}: #{MoveRequest::HOLDERS.to_sentence}. OPNsense's host alias follows " \
                  "the DNS record within its time to live (an hour), so grants to #{name} catch up by #{(Time.current + 1.hour).utc.strftime('%H:%M')} UTC.")
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "#{name}'s network card moved, but the worker couldn't read it over the vSphere API (#{log.mask(e.message)}): Plan again once it can")
    end

    def finish_move_or_refresh(change, workspace, log)
      finish_move(change, workspace, log)
    rescue StandardError
      refresh(change, log)
      raise
    end

    # An address Kea hands out on the tenant's /28: never its network, gateway or broadcast address.
    def moved_address(guest, name, tenant)
      first, last = tenant.pool_range
      guest.ipv4(name)&.then { (first.to_i..last.to_i).cover?(IPAddr.new(_1).to_i) ? _1 : nil }
    end

    # Restarting needs VirtualMachine.Interact.Reset (owner, 2026-12-12), which the VM account may still lack: then the
    # owner restarts it by hand, and the worker waits all the same. A VM vSphere doesn't find by name can't come back.
    def restart(guest, name, log)
      raise Runs::Failure.new("error", "vSphere has no VM named #{name} to restart: its network card moved; find it, then Plan again") unless guest.reboot(name)

      log.console("Restarting #{name} so it asks the tenant's DHCP for an address.")
    rescue VsphereGuestinfo::Error => e
      log.console("vSphere wouldn't restart #{name} (#{log.mask(e.message)}): restart it by hand now; the worker waits for its new address.")
    end

    def wait_for_address(guest, name, tenant, log)
      deadline = monotonic + self.class::MOVE_TIMEOUT.to_i
      loop do
        pause(self.class::MOVE_POLL)
        found = moved_address(guest, name, tenant) and return found
        next if monotonic < deadline

        raise Runs::Failure.new("error", "#{name} has no address on #{tenant.cidr} after #{self.class::MOVE_TIMEOUT.in_minutes.to_i} minutes: check that its network uses " \
                                         "DHCP, not a static address, that the uplink carries VLAN #{tenant.vlan_id} and that Kea serves #{tenant.interface_name}, then Plan again")
      end
    end

    # The second plan (ADR 0021 section 4), targeted at the VM's record and under the root's lock like any apply: only
    # that record may change, as its address did.
    def dns(change, workspace, log, name)
      root = root_dir(workspace, change.root)
      Runs::TerraformLock.hold(change.root) do
        plan = terraform_plan(log, workspace, root, lock: true, target: "module.#{name}.cloudflare_record.this")
        record = /\Amodule\.#{Regexp.escape(name)}\.cloudflare_record\.this(?:\[0\])?\z/
        other = plan.resource_actions.reject { |address, actions| record.match?(address) && actions == [ "update" ] }.keys
        if other.any?
          raise Runs::Failure.new("refused", "the plan for #{name}'s DNS record also changes #{other.first(3).to_sentence}: nothing more was applied; Plan again to review it")
        end
        next log.console("#{name}'s DNS record already has its new address.") if plan.resource_actions.empty?

        terraform_apply(log, workspace, root)
        log.console("Applied #{name}'s DNS record.")
      end
    end

    # A moved VM's access file follows it into its tenant (AccessRequest.follow_move!), in a change of its own. A failure
    # is only logged: the move is applied, and the VM's Access card writes the file as its tenant's with its next change.
    def access_follows(change, run, log)
      return unless change.kind == "move" && change.applied?

      instance = Instance.current.find_by(tenant: change.root, name: change.instance_name) or return
      onto = Tenant.by_key(change.root)&.network_tenant&.name || Tenants::Roots.name_of(change.root)
      if (open = ChangeRequest.pending_access(instance))
        return log.console("Change ##{open.id} for #{instance.name}'s access is open, so its access file isn't moved onto tenant #{onto} yet: " \
                           "its Access card does it with its next change.")
      end

      follow = AccessRequest.follow_move!(instance, actor: run.starter)
      log.console("Change ##{follow.id} moves #{instance.name}'s access rules onto tenant #{onto}: its egress becomes the tenant's.") if follow
    rescue StandardError => e
      log.console("Couldn't open the change that moves #{change.instance_name}'s access rules (#{e.class.name.demodulize}); its Access card does it with its next change.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # A retired VM in a tenant may hold some of its tenant's egress (AccessRequest#tenant_egress): its access file's
    # removal, opened beside the retire, takes that egress from the whole tenant. Said here and on the Retire card.
    def tenant_egress_lost(change, log)
      return unless change.kind == "retire" && change.applied?

      instance = Instance.find_by(tenant: change.root, name: change.instance_name) or return
      lost = RetireRequest.new(instance:).tenant_egress
      return if lost.empty?

      log.console("Tenant #{Tenant.by_key(change.root)&.network_tenant&.name || Tenants::Roots.name_of(change.root)} loses egress to #{RetireRequest.egress_words(lost)} when #{instance.name}'s access file is removed: " \
                  "add it on another of its VMs once that's applied.")
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def pause(seconds) = sleep(seconds)

    # After a tenant's change: its first starts the interface's assignment, its second makes it ready (ADR 0021
    # section 5). A failure to start the assignment is only logged: the change is applied, and the tenant's page offers it.
    def tenant_next(change, run, log)
      return unless change.kind == "tenant" && change.applied?

      tenant = Tenant.by_key(change.tenant_key) or return
      return deletion_next(tenant, change, run, log) if %w[drop remove].include?(change.tenant_step)

      log.console("Tenant #{tenant.name}'s root #{tenant.root} is written, with its first, empty state.") if tenant.root_written!(change)
      return if change.tenant_step == "root"

      if change.tenant_step == "assign"
        # Only the tenant's own change 2, for the interface it recorded, makes it ready.
        return unless tenant.assign_change_request_id == change.id && tenant.interface_identifier.present?

        tenant.update!(state: "ready")
        log.console("Tenant #{tenant.name} is ready.")
      elsif tenant.start_assignment!(actor: run.starter)
        log.console("Assigning #{tenant.interface_name}'s interface in OPNsense in a run of its own.")
      end
    rescue StandardError => e
      log.console("Couldn't take the tenant's next step (#{e.class.name.demodulize}); the tenant's page offers it again.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # A deleting tenant's own change applied (part 5): its rules gone (drop), the worker unassigns its interface; its VLAN
    # device and port group gone (remove), the row goes, freeing its VLAN ID and /28.
    def deletion_next(tenant, change, run, log)
      return unless tenant.state == "deleting" && tenant.delete_change_request_id == change.id

      result = Tenant.transaction { tenant.advance_deletion!(actor: run.starter) }
      log.console(result == :cleared ? "Tenant #{tenant.name} is deleted: VLAN #{tenant.vlan_id} and #{tenant.cidr} are free again." :
                                       "Unassigning #{tenant.interface_name}'s interface in OPNsense in a run of its own.")
    end

    def settle_agent_version(change, log)
      change.update!(state: "applied")
      log.console("Merged: VMs requested and images built from now on use fleet agent #{change.agent_version}. Nothing to apply: no VM changes.")
    end

    # Whether a requested VM boots with cloud-init's grow-root timer, which grows a bigger disk in the guest by itself:
    # whether main's template, which it was created from, has it (review R91-4). Later template changes don't reach it.
    GROW_ROOT_TEMPLATE = "repo/tf-config/modules/cloud-init/templates/cloud-init-userdata.yaml.tftpl".freeze

    # A request's VM grows its disk by itself or not for as long as it exists: recorded on its instance (VM-ONE-SHAPE),
    # which Resize reads, and which TENANT-MOVE carries with the row. An instance row from a VM of the same name retired
    # before is the new VM's now; a new name's row is made by the next plan, which copies it (Runs::InstanceSync).
    def guest_grows_disk_on_instance(change)
      return unless change.kind == "request"

      Instance.find_by(tenant: change.root, name: change.instance_name)&.update!(guest_grows_disk: change.guest_grows_disk)
    end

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
      Runs.refresh_plans!(roots: [ change.root ], actor: Audit::SYSTEM)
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
