module Runs
  # A volume's Detach (VOLUME-DELETE-ATTACHED, "The order"; ADR 0017), inside the apply job. Terraform changes nothing in it:
  # by its source it would delete the file before it takes the disk off, and on an instance created from an image it never
  # takes it off. So it only plans, to check, and the worker takes the disk off over the vSphere API, keeping its file.
  #
  # Before the merge, holding the root's lock from the final checks to the end: the account may take disks off, no service
  # has data on the volume, the VM has the volume's file once, and the pull request merged with main as it is now plans the
  # one change that was approved (TerraformPlan#detach_refusal). Then the guest closes the folder underneath, unmounts the
  # volume and proves that nothing holds it. Whatever stops it, the volume is mounted again and nothing was merged.
  #
  # The merge takes the root's hold (MoveWork#merge_move!). From then on main says the volume is unattached and the change
  # can only be finished: the proof is made again, the disk read again, and taken off. It ends once no VM on the host has the
  # file, in its disks or its snapshots (VsphereDisks). One more plan then saves what Terraform read, when it changes nothing.
  #
  # Each act is recorded before it is done (DetachChange#detach_step!), and what to say of a stop is the change's page's
  # (DetachPage); the failure is only its reason.
  module DetachWork
    extend ActiveSupport::Concern
    include VolumeSequence

    # Runs that mount volumes or start containers on an instance: none may be going when the volume is unmounted, and none
    # starts until the change is over (Runs::DetachBlock).
    RUNS_WAIT = 30.minutes
    UNMOUNT_TASK = "TASK [volumes : Unmount the volume"
    PERMISSION = "The console's ESXi user needs the permission to remove disks: add it, then try again".freeze

    private

    def execute_detach(change, run, log)
      waited = run.ci_wait.to_h
      failing_change(change, from: "applying") do
        raise Runs::Failure.new("refused", "the change has no approval") unless change.approved_plan_hash && change.approved_head_sha

        steps.start(:final_checks)
        merged_on_github!(change, log) unless change.merged?
        refuse_held!(change) unless change.merged?
        await_checks!(change, run, log)
        refuse_held!(change) unless change.merged?
        refuse_unfinished_takeover_unmerged!(change, run, log)
        hold_merged!(change) if change.merged?
        await_instance_runs!(change, run, log, waited)
        in_workspace(run) do |workspace|
          Runs::TerraformLock.hold(change.root) { detach(change, run, log, workspace) }
        end
        log.console("#{change.volume_name} is off #{change.instance_name}.")
      end
      refresh(change, log)
    end

    def detach(change, run, log, workspace)
      if change.merged?
        run.update_columns(commit_sha: clone(log, workspace))
      else
        ready_to_detach!(change, run, log, workspace)
        unmount_and_merge!(change, run, log, workspace)
      end
      take_off!(change, log, workspace)
      detached!(change, log, workspace)
    end

    # GitHub is asked first, whatever the step: the pull request may have been merged by hand, or by an earlier run whose
    # answer was lost. Merged at another commit than the approved one, the change stops, and Try again asks for approval.
    def merged_on_github!(change, log)
      head = ask_github { github.merged_head(change.pr_number) } or return
      merge = ask_github { github.merge_of(change.pr_number, branch: change.branch) } or return
      other = ("Pull request ##{change.pr_number} was merged on GitHub at another commit than you approved" if head != change.approved_head_sha)
      change.detach_merged!(merge, head:, failure: other)
      log.console("Pull request ##{change.pr_number} was merged on GitHub already, as #{merge[0, 7]}.")
      raise Runs::Failure.new("refused", other) if other
    end

    def ask_github
      yield
    rescue Runs::Failure => e
      @run_log.console(e.message)
      raise Runs::Failure.new("error", "GitHub can't be reached. Nothing was done. Try again later")
    end

    # Queued and running ones are waited for, parked, for up to RUNS_WAIT, but not one that waits for this run itself. waited: the wait
    # this run was parked with.
    def await_instance_runs!(change, run, log, waited)
      busy = Runs::DetachBlock.going(change.root, change.instance_name).find { !waits_for_this?(_1) } or return
      since = (Time.zone.parse(waited["since"]) if waited["state"] == "runs") || Time.current
      what = "#{change.instance_name}'s #{busy.job_type.humanize(capitalize: false)} run"
      raise Runs::Failure.new("refused", "#{what} didn't end in #{RUNS_WAIT.in_minutes.to_i} minutes: try again once it has") if since <= RUNS_WAIT.ago

      ci_wait!(run, log, { "state" => "runs", "since" => since.iso8601, "said" => "Waiting for #{what} to end first." })
    end

    # Whether an apply is parked behind this run, itself or through the one it waits for: a services change's, approved later and with
    # its tunnel in the same root, or moving its data once this one has its turn. It writes nothing until this one has ended.
    def waits_for_this?(other)
      return false unless %w[apply service_apply].include?(other.job_type) && other.parked?

      change = ChangeRequest.find_by(id: other.parameters["change_request"]) or return false
      if (earlier = earlier_apply(change, other))
        return earlier.id == @run.id || waits_for_this?(earlier)
      end

      DataMoveHold.at_work(change)&.apply_run_id == @run.id
    end

    # The final checks. Nothing is touched, whatever they find.
    def ready_to_detach!(change, run, log, workspace)
      raise Runs::Failure.new("refused", "#{change.instance_name} runs the console: a volume can't be detached from it") if console_has?(change)

      main = clone(log, workspace, depth: nil) # whole: the pull request is merged with it
      run.update_columns(commit_sha: main)
      merge_with_main!(change, log, workspace, again: "ask for it again")
      refuse_in_use!(change, workspace.join("repo"), merged: false)
      refuse_unable!(change, log)
      ready_disk!(change, log)
      plan = plan_change(log, workspace, change, lock: true)
      run.update_columns(summary: plan.summary)
      return if plan.approved_as?(change.approved_plan_hash)

      waits_for_approval!(change, run, plan, head_sha: change.approved_head_sha, base_sha: main, workspace:)
      raise Runs::Failure.new("needs_approval", "something else changed since the approval: nothing was done, and the new plan waits for approval")
    end

    # Whether the account may take the disk off, read the way the last passing Test saw work (Integrations::RemoveDisk).
    # When no way can tell, the host's answer to the request is the last word.
    def refuse_unable!(change, log)
      way = Integrations::RemoveDisk.way(@integrations["vsphere"]) or return
      check = Integrations::Check.for(@integrations["vsphere"], credential: @credentials["vsphere"], log:, beat: -> { @run.beat! })
      raise Runs::Failure.new("refused", PERMISSION) if check.remove_disk?(way, change.instance_name) == false
    end

    def ready_disk!(change, log)
      machine = vsphere { disks.machine(change.instance_name) } or raise Runs::Failure.new("refused", "vSphere has no VM called #{change.instance_name}")
      raise Runs::Failure.new("refused", "Start #{change.instance_name} first, then try again") unless machine.power == "poweredOn"

      removable!(change, machine)
      refuse_unread!(elsewhere!(change)) # after the merge, either would keep the tenant waiting
      log.console("#{change.instance_name} has #{change.volume_path} once, at unit #{change.detach_fact('unit')}, with no snapshot.")
    end

    def removable!(change, machine)
      raise Runs::Failure.new("refused", "Remove #{change.instance_name}'s snapshot in ESXi, then try again") if machine.snapshots

      disks.removable!(machine, VsphereDisks.file(change.volume_path), id: change.detach_fact("vm"), unit: change.detach_fact("unit"))
    rescue VsphereDisks::NotTaken => e
      raise Runs::Failure.new("refused", e.message)
    end

    # The volume is off its mounts when the merge is asked for, and mounted again when it didn't happen, or may not have: tried
    # again, GitHub is asked first, and a merged one is unmounted again.
    def unmount_and_merge!(change, run, log, workspace)
      unmount_proven!(change, log, workspace)
      merge_move!(change, log)
    rescue Runs::Parked, Runs::Ended
      raise
    rescue StandardError => e
      raise if change.reload.merged? || !change.unmounted?

      mount_again!(change, log, workspace)
      raise
    end

    # The guest's part (opw-volume-unmount --prove), again right before the disk is taken off. Fails with who still uses it.
    def unmount_proven!(change, log, workspace)
      again = change.unmounted?
      await_instance_runs!(change, @run, log, {}) until Runs::DetachBlock.claim!(change) { waits_for_this?(_1) }
      steps.start(:unmount_volume)
      first = change.touched_at.nil?
      change.touched!
      after = @run.log_lines.maximum(:position) || 0
      recap = volume_ansible.unmount(log, workspace, change.root, change.instance_name, change.volume_name, options: [ "--prove", *("--again" if again) ])
      if recap&.finished?
        change.detach_step!("unmounted", holder: nil, proven: true)
        @unmounted_here = true
        return log.console("Unmounted #{change.volume_name} on #{change.instance_name}. It isn't mounted anywhere on #{change.instance_name} any more.")
      end

      ran = @run.log_lines.where("position > ? AND text LIKE ?", after, "#{UNMOUNT_TASK}%").exists?
      not_unmounted!(change, ran:, again:, first:, said: unmount_said(after))
    end

    # ran: whether the guest's script started. Until it did, nothing changed on the instance.
    def not_unmounted!(change, ran:, again:, first:, said:)
      unless ran
        change.never_touched! if first
        change.detach_step!(again ? "unmounted" : nil, unmounted: (true if again))
        raise Runs::Failure.new("check_failed", "Fix or turn off #{change.instance_name}, then try again") if change.merged?

        raise Runs::Failure.new("check_failed", volume_ansible.problem(change.instance_name) || "Couldn't get into #{change.instance_name}")
      end

      who = said[/couldn't unmount \S+: (.+) still uses it/, 1] || said[/still mounted for (.+)/, 1] || said[/unmounted, but (.+) still has files open/, 1]
      change.detach_step!("unmounted", holder: who, proven: nil) # something has it again, or may
      raise Runs::Failure.new("exit_status", "Empty /srv/#{change.volume_name} on the system disk first") if said.include?("on the system disk, under the volume, isn't empty")
      raise Runs::Failure.new("exit_status", "#{who.upcase_first} still uses it.") if who

      raise Runs::Failure.new("exit_status", said.presence&.upcase_first || "The unmount didn't finish: read its log")
    end

    # The unmount script's own words for why it stopped, from the play's lines.
    def unmount_said(after)
      text = @run.log_lines.where("position > ? AND text LIKE '%opw-volume-unmount: %'", after).order(:position).pluck(:text).last.to_s
      text[/opw-volume-unmount: (.+?)(?:\\n|"|\z)/, 1].to_s
    end

    # Mounts the volume again, by the unit it has, whatever main says of it by now, and opens the folder underneath. Failing
    # to is said with why it was needed: the page says the volume is attached but not mounted.
    def mount_again!(change, log, workspace)
      change.detach_step!(change.detach_step, proven: nil) # before it starts: a worker that dies in it leaves it mounted, or not
      recap = volume_ansible.mount(log, workspace, change.root, change.instance_name, { "name" => change.volume_name, "unit" => change.detach_fact("unit") })
      unless recap&.finished?
        change.detach_step!("unmounted", mount_failed: true)
        return log.console("Couldn't mount #{change.volume_name} on #{change.instance_name} again.")
      end

      change.detach_step!(nil, unmounted: nil, mount_failed: nil)
      log.console("Mounted #{change.volume_name} on #{change.instance_name} again. #{change.merged? ? 'Nothing was taken off.' : 'Nothing was merged or taken off.'}")
    rescue Runs::Failure => e
      change.detach_step!("unmounted", mount_failed: true)
      log.console("Couldn't mount #{change.volume_name} on #{change.instance_name} again: #{e.message}")
    end

    # Merged: read again, proven again, and off. What the host has decides, never what an earlier run believed.
    def take_off!(change, log, workspace)
      machine = before_off { still_on(change, log) } or return log.console("No VM on the host has #{change.volume_path}: it is off already.")
      off = machine.power == "poweredOff"
      if off
        steps.start(:unmount_volume)
        log.console("#{change.instance_name} is off, so nothing there uses #{change.volume_name}.")
        steps.done(note: :was_off)
      else
        latest_main!(log, workspace)
        refuse_not_kept!(change, workspace)
        refuse_used_on_main!(change, workspace) unless change.unmounted? # merged by hand, before any of this
        checkout_main!(log, workspace, change) # the clone may still be the pull request's
        unmount_proven!(change, log, workspace)
      end
      steps.start(:detach_volume)
      latest_main!(log, workspace) # it may have changed since the approval, and meanwhile
      refuse_not_kept!(change, workspace)
      request_off!(change, log, workspace, off:)
    end

    # As main has it now, so putting main right is a way on.
    def refuse_used_on_main!(change, workspace)
      refuse_in_use!(change, workspace.join("repo"), merged: true)
    rescue Runs::Failure => e
      raise e.exception("#{e.message}. Change that on main, or take #{change.volume_name} off #{change.instance_name} in ESXi, then try again")
    end

    # What stops it before the volume is touched again isn't a failed unmount, when this run has done that already.
    def before_off
      yield
    rescue Runs::Failure
      steps.start(:detach_volume) if @unmounted_here
      raise
    end

    # The VM to take the disk off, or nil when no VM has the file any more.
    def still_on(change, log)
      return if off_everywhere?(change)

      name = change.instance_name
      raise Runs::Failure.new("refused", "#{name} runs the console: take #{change.volume_name} off it in ESXi, then try again") if console_has?(change)

      machine = vsphere { disks.machine(name) }
      raise Runs::Failure.new("error", "vSphere's answers about #{name} differ: try again") unless machine&.has?(VsphereDisks.file(change.volume_path))

      ask_for_another!(change, machine)
      removable!(change, machine)
      refuse_unable!(change, log) # before anything more is unmounted
      # Off proves nothing of a volume this change never unmounted: its line in fstab, or data not written out.
      raise Runs::Failure.new("refused", "Start #{name} first, then try again. If it can't start, take #{change.volume_name} off it in ESXi, then try again") if machine.power != "poweredOn" && !(machine.power == "poweredOff" && change.detach_fact("proven"))

      machine
    end

    def console_has?(change) = MoveRequest.console_named?(change.root, change.instance_name)

    # The VMs that have the file, once none but the change's instance has. Another is said by its name.
    def elsewhere!(change)
      having = vsphere { disks.having(change.volume_path) }
      other = having.names.find { _1 != change.instance_name }
      raise Runs::Failure.new("refused", "#{other} has #{change.volume_name} now. Take it off there in ESXi, then try again") if other

      having
    end

    # A VM the host doesn't describe may have the file.
    def refuse_unread!(having)
      return if having.unread.empty?

      raise Runs::Failure.new("error", "vSphere can't say which disks #{having.unread.first(3).to_sentence} #{having.unread.one? ? 'has' : 'have'}. Look at that in ESXi, then try again")
    end

    # Whether no VM on the host has the file. Not known, it is a failure that names the VM.
    def off_everywhere?(change)
      having = elsewhere!(change)
      return false if having.names.any?

      refuse_unread!(having)
      true
    end

    # A VM made again under the instance's name, or the disk at another unit, isn't what was approved.
    def ask_for_another!(change, machine)
      unit = disk_unit(change, machine)
      made_again = machine.id != change.detach_fact("vm")
      return unless made_again || unit != change.detach_fact("unit")

      name, at = change.instance_name, "#{change.volume_name} is at SCSI unit #{unit}"
      why = made_again ? "#{name} was made again outside the console. #{at} there." : "#{at} on #{name} now, moved outside the console."
      change.detach_asks!(vm: machine.id, unit:, why:)
      raise Runs::Failure.new("needs_approval", "#{why} Approve it for that. Nothing was taken off")
    end

    # Where the VM has the disk, by its file; as recorded when only a snapshot has it, which removable! refuses.
    def disk_unit(change, machine) = machine.disks.find { _1.chain.include?(VsphereDisks.file(change.volume_path)) }&.unit || change.detach_fact("unit")

    # Merged with no approval that stands, as by hand on GitHub: vSphere is asked first. Off everywhere, it is over. Else the
    # owner is asked for this disk on this VM. No clean plan is needed: none is applied, and other drift, or a disk that is
    # half gone, could keep one from ever being made. Main must keep the volume, unattached, or its file could be deleted.
    def ask_merged(change, run, log, workspace)
      main = clone(log, workspace)
      run.update_columns(commit_sha: main)
      if off_everywhere?(change)
        change.detach_done!(gone: file_gone?(change, log))
        return log.console("No VM on the host has #{change.volume_path}: it is off already.")
      end

      refuse_not_kept!(change, workspace)
      machine = vsphere { disks.machine(change.instance_name) } or raise Runs::Failure.new("error", "vSphere's answers about #{change.instance_name} differ: try again")
      change.detach_asks!(vm: machine.id, unit: disk_unit(change, machine), head: main, why: "It was merged on GitHub without your approval.")
      log.console("#{change.instance_name} still has #{change.volume_path}: waiting for approval to take it off.")
    end

    def refuse_not_kept!(change, workspace)
      own = workspace.join("repo", change.target_path)
      quoted = change.volume_path.to_json
      raise Runs::Failure.new("refused", "Main still has #{change.volume_name} on #{change.instance_name}. Put main right, then try again") if own.file? && own.read.include?(quoted)
      return if own.dirname.glob("*.tf").any? { _1.read.include?(quoted) }

      raise Runs::Failure.new("refused", "Main doesn't have #{change.volume_name} any more, so its file could be deleted. Put it back in main, then try again")
    end

    def request_off!(change, log, workspace, off:)
      change.touched!
      change.detach_step!("detaching")
      disks.take_off(change.instance_name, change.volume_path, id: change.detach_fact("vm"), unit: change.detach_fact("unit"), off:)
      log.console("Took #{change.volume_path} off #{change.instance_name}. Its file is kept.")
    rescue VsphereDisks::Denied => e
      log.console("vSphere denied it: #{e.message}")
      change.detach_step!("unmounted")
      mount_again!(change, log, workspace)
      raise Runs::Failure.new("refused", PERMISSION)
    rescue VsphereDisks::NotTaken => e
      change.detach_step!("unmounted")
      raise Runs::Failure.new("error", "#{e.message}: try again")
    rescue VsphereDisks::Fault => e
      change.detach_step!("unmounted")
      raise Runs::Failure.new("error", vsphere_said(e))
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      # It may have been done: what the host has now says. Unread, the step stays, and the page says that it isn't known.
      return log.console("#{vsphere_said(e)}. But no VM on the host has #{change.volume_path} any more: it is off, and its file is kept.") if off_everywhere?(change)

      change.detach_step!("unmounted")
      raise Runs::Failure.new("error", vsphere_said(e))
    end

    def vsphere_said(error) = "vSphere said: #{masked(error.message).first(200).delete_prefix('the host answered ').sub(/\AHTTP \d+: /, '').delete_suffix('.')}"

    # Off: the hold goes with the change, whatever else is left to say.
    def detached!(change, log, workspace)
      steps.start(:detach_volume)
      raise Runs::Failure.new("error", "#{change.instance_name} still has #{change.volume_name}: try again") unless off_everywhere?(change)

      change.detach_step!("detached", unmounted: nil, proven: nil, holder: nil)
      save_what_terraform_read(change, log, workspace)
      change.detach_done!(gone: file_gone?(change, log))
      steps.done
    end

    # Only a note on the change's page: the disk is off, whatever the datastore answers.
    def file_gone?(change, log)
      disks.file?(change.volume_path) == false
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      log.console("Couldn't look for #{change.volume_path} on the datastore: #{vsphere_said(e)}.")
      false
    end

    # One more plan: applied only when it changes nothing, which saves what Terraform read. Anything else in it is ordinary
    # drift, which Instances shows; and one that can't be made is only logged.
    def save_what_terraform_read(change, log, workspace)
      checkout_main!(log, workspace, change)
      root = root_dir(workspace, change.root)
      plan = terraform_plan(log, workspace, root, lock: true)
      return log.console("Terraform would change something else now (#{plan.summary}): that isn't part of this, and wasn't applied.") if plan.resource_changes.any? || plan.output_changes.any?

      terraform_apply(log, workspace, root)
    rescue Runs::Ended
      raise
    rescue StandardError => e
      log.console("Terraform's last plan couldn't be made (#{e.is_a?(Runs::Failure) ? e.message : e.class.name.demodulize}): the next refresh makes it.")
    end

    # The clone at main as it is now.
    def latest_main!(log, workspace)
      repo = workspace.join("repo").to_s
      remote_git(log, workspace, [ "git", "fetch", "--quiet", "origin", "main" ], chdir: repo)
      git(log).run([ "git", "checkout", "--quiet", "--force", "--detach", "FETCH_HEAD" ], env: base_env(workspace), chdir: repo)
      @on_merged = false
    end

    # The clone at the merged commit, whatever it had.
    def checkout_main!(log, workspace, change)
      repo = workspace.join("repo").to_s
      return if @on_merged

      remote_git(log, workspace, [ "git", "fetch", "--quiet", "origin", change.merge_sha ], chdir: repo)
      git(log).run([ "git", "checkout", "--quiet", "--force", "--detach", change.merge_sha ], env: base_env(workspace), chdir: repo)
      @on_merged = true
    end

    def disks = (@disks ||= VsphereDisks.new(settings: @integrations["vsphere"].settings, password: @credentials["vsphere"], beat: -> { @run.beat! }))

    def vsphere
      yield
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", vsphere_said(e))
    end

    def volume_ansible = (@volume_ansible ||= Runs::VolumeAnsible.new(run: @run, credentials: @credentials, ssh_user: @ssh_user))
  end
end
