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
        run.update_columns(commit_sha: commit)
        root = root_dir(workspace, run.root)
        refuse_bound_values!(workspace, root)
        plan = terraform_plan(log, workspace, root, record_settings: true) # main's head
        # The network project has OPNsense's rules and the host root tenants' port groups; neither has VMs (ADR 0016, 0021).
        unless Tenants::Roots.without_vms?(run.root)
          Runs::InstanceSync.new(run:, tenant: run.root, plan:, now: Time.current, repo: workspace.join("repo")).call
          Tenant.where(key: run.root).update_all(drift: plan.drift_elsewhere, updated_at: Time.current) # the rest of its root (APPLY-MAIN)
          # Its volumes, attached or not, for the Disks screen (VOLUME-DISKS).
          Runs::VolumeSync.new(run:, tenant: run.root, plan:, now: Time.current, repo: workspace.join("repo")).call
          read_volume_sizes(run, log)
          grow_filesystems(run, log)
          # What main says about the tenant's services, for the web app, which has no checkout (P4-INSTALL).
          Runs::ServicesSync.new(repo: workspace.join("repo"), tenant: run.root, names: plan.instances.map(&:name), commit_sha: commit, log:, since: run.started_at).call
          Runs::SshKeysSync.new(repo: workspace.join("repo"), tenant: run.root, log:, now: run.started_at || Time.current, names: plan.instances.map(&:name)).call
          # Each tunnel's route records as main's plan finds them, for the Tunnel tab (CLOUDFLARE-TUNNEL-SERVICE).
          TunnelRead.record_dns!(tenant: run.root, records: plan.tunnel_records, run:, except: ChangeRequest.renames_unsettled(run.root, seen: plan.instances.map(&:name), since: run.started_at))
        end
        run.update_columns(summary: plan.summary)
        log.console(plan.summary)
        read_legacy_root(run, log, workspace, root) if Tenants::Roots.legacy?(run.root)
      end
    end

    private

    # A volume's Grow left its filesystem as it was, its instance off (owner, 2026-12-21): the first plan that sees the
    # instance the volume is attached to now running starts the volumes run on it, once, which grows the filesystem
    # online. Its success clears the change's mark (Runs::VolumesJob); a failure leaves the Disks tab's Grow filesystem. Marks are
    # matched by the volume's path, which is one file on the shared datastore whatever root declares it, so a tenant move
    # or rename keeps them (review of #358). A mark whose volume is gone or no longer attached is cleared: an Attach's own
    # volumes run grows the filesystem.
    def grow_filesystems(run, log)
      paths = Volume.current.where(tenant: run.root).pluck(:path)
      marks = ChangeRequest.where(kind: "volume_grow").where.not(filesystem_ungrown_at: nil)
      marks.where(root: run.root).or(marks.where(volume_path: paths)).order(:id).each do |change|
        found = Volume.current.where(path: change.volume_path).to_a
        volume = found.find { _1.tenant == run.root } || found.first
        next filesystem_mark_dropped(change, volume, log) unless volume&.instance_name
        next if volume.tenant != run.root || change.filesystem_auto_started_at

        grow_filesystem(change, volume, log)
      end
    end

    def filesystem_mark_dropped(change, volume, log)
      change.update_columns(filesystem_ungrown_at: nil)
      log.console("#{change.volume_path} is #{volume ? 'attached to no instance' : 'gone'} now: change ##{change.id} no longer waits to grow its filesystem.")
    end

    # Once, and only while no other volume change is open on the instance (ChangeRequest.open_volume_change): a Delete may
    # have unmounted its volume, or a Grow be shutting the instance down. Then the next plan tries again.
    def grow_filesystem(change, volume, log)
      name = volume.instance_name
      instance = Instance.current.find_by(tenant: volume.tenant, name:)
      return unless instance&.running?

      if (open = ChangeRequest.open_volume_change(volume.tenant, name, except: change.id))
        return log.console("#{name} is running again, but change ##{open.id} (#{open.title}) is open on it: a plan once it is done starts the volumes step, which grows #{change.volume_path}'s filesystem.")
      end

      # Nor while a rebuild holds it: its own volumes run comes first (VOLUME-REBUILD; review of #359). Or a switch of maintenance.
      moving = DataMoveHold.refusal(instance.tenant, instance.name)
      if moving || RebuildRequest.busy_refusal(instance)
        holder = if moving then "a move of its data" else RebuildRequest.switch_refusal(instance) ? "a switch of maintenance" : "a rebuild" end
        return log.console("#{name} is running again, but #{holder} holds it: a plan once it is done starts the volumes step, which grows #{change.volume_path}'s filesystem.")
      end

      started = Runs.mount_volumes!(tenant: volume.tenant, name:, actor: Audit::SYSTEM)
      change.update_columns(filesystem_auto_started_at: Time.current)
      log.console("#{name} is running again: #{started ? 'started' : 'a volumes run is already on its way for'} the volumes step, which grows #{change.volume_path}'s filesystem.")
    rescue StandardError => e
      log.console("Couldn't start the volumes step on #{name} (#{e.class.name.demodulize}): the next plan tries again, or Grow filesystem on its Disks tab starts it.")
      Rails.error.report(e, handled: true, source: "runs")
    end

    # Each volume's size as vSphere has it (VOLUME-DISKS part 3): the provider never reads an attached one's, no VM
    # reports an unattached one's, and Terraform's state isn't trusted for either. Best effort: a reading that fails is
    # logged, and that volume keeps what it had, if anything.
    def read_volume_sizes(run, log)
      volumes = Volume.current.where(tenant: run.root).order(:path)
      attached, unattached = volumes.where.not(attached_to: nil).to_a, volumes.where(instance_name: nil, attached_to: nil).to_a
      return if attached.empty? && unattached.empty?

      guest = VsphereGuestinfo.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! })
      read_attached_sizes(guest, attached, log) if attached.any?
      read_unattached_sizes(guest, unattached, log) if unattached.any?
    end

    # Through the VM each is attached to, as the plan saw it.
    def read_attached_sizes(guest, volumes, log)
      read = volumes.count do |volume|
        volume.update!(real_gb: guest.attached_disk_gb(volume.attached_to, volume.path))
      rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
        log.console("Couldn't read #{volume.path}'s size from vSphere (#{masked(e.message).first(200)}).")
        false
      end
      log.console("Read #{read} attached #{read == 1 ? "volume's size" : "volumes' sizes"} from vSphere.")
    end

    # With the datastore's browser, which reads each file (Datastore.Browse), signed in once.
    def read_unattached_sizes(guest, volumes, log)
      found = guest.file_disk_gbs(volumes.map(&:path))
      read = volumes.reject { found[_1.path].is_a?(VsphereGuestinfo::Error) }
      read.each { _1.update!(real_gb: found[_1.path]) }
      log.console("Read #{read.size} unattached #{read.one? ? "volume's size" : "volumes' sizes"} from the datastore.")
      (volumes - read).each { log.console("Couldn't read #{_1.path}'s size from vSphere (#{masked(found[_1.path].message).first(200)}).") }
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      log.console("Couldn't read unattached volumes' sizes from vSphere (#{masked(e.message).first(200)}): check that the vSphere account has Datastore > Browse datastore.")
    end

    # What a legacy tenant's Delete card needs (LEGACY-TENANT-DELETE), since the web app has no checkout: its state's
    # managed resources, read with the state bucket's key alone, for the bucket and the tenant's own prefix, and never
    # logged; its folder's files and the port groups its providers.tf passes; recorded with this run, whose summary is its
    # last plan's. Best effort and without the root's apply lock (review of #250): an apply may run meanwhile, and a
    # reading that fails is logged and the card keeps the last one. A backend.tf that isn't the bucket's gcs backend at
    # the tenant's prefix is recorded as unreadable, so the card refuses until it's fixed. The proposal and the apply read
    # it again holding the lock.
    def read_legacy_root(run, log, workspace, root)
      tenant = Tenant.current.find_by(key: run.root) or return
      contents = root_contents(root)
      if (backend = backend_refusal(root, prefix: tenant.state_prefix))
        tenant.update!(root_resources: nil, root_checked_at: Time.current, root_check_run: run, **contents)
        return log.console("#{tenant.root}/#{backend}: its state wasn't read for its Delete card.")
      end

      dir = scratch(workspace)
      resources = state_resources(log, dir, root_dir(dir, run.root), prefix: tenant.state_prefix)
      tenant.update!(root_resources: resources.size, root_checked_at: Time.current, root_check_run: run, **contents)
      log.console("#{tenant.label}'s state holds #{resources.size} managed #{resources.one? ? 'resource' : 'resources'}.")
    rescue Runs::Failure, StandardError => e
      log.console("Couldn't read #{tenant.root}'s state for its Delete card (#{e.is_a?(Runs::Failure) ? e.message : e.class.name.demodulize}): it keeps its last reading.")
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  end
end
