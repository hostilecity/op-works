# An instance's Disks tab in words (INSTANCE-DISKS-TAB; mockups instance-disks*.html; screen principles, owner,
# 2026-12-21): each disk's use, buttons and one status line, and what its dialogs say. Nothing here decides anything: the
# requests' refusals do, again when a form is posted.
module InstanceDisksHelper
  # One of a card's buttons, or its reason in its place. key: as InstanceDisks::ACTIONS; said: its words for screen readers.
  DiskAction = Data.define(:key, :label, :path, :id, :said, :reason)

  # A dialog of the tab's: where its form goes and which button opened it; problems: what isn't about a field on it; field,
  # now and floor: a Grow's size, today's, and what the new one must be more than.
  DiskDialog = Data.define(:title, :button, :scope, :url, :opener, :problems, :field, :now, :floor) do
    def initialize(field: nil, now: nil, floor: nil, **rest) = super
  end

  def instance_disks = (@instance_disks ||= InstanceDisks.new(instance: @instance, settings: instance_settings))

  # The tab, or a dialog open on it (dialog: grow, with a volume's id for one; add; attach).
  def disks_tab_path(instance, **) = instance_path(instance, tab: "disks", **)

  # What stops every change of the instance's disks, said once above them, or nil.
  def disks_blocked
    return @disks_blocked if defined?(@disks_blocked)

    @disks_blocked = setting_reason(:grow, ResizeRequest.new(instance: @instance, disk_only: true))
  end

  # What stops Add volume and Attach volume alone, or nil.
  def volumes_blocked
    return @volumes_blocked if defined?(@volumes_blocked)

    @volumes_blocked = VolumeRequest.new(action: "add", instance_id: @instance.id).blocked
  end

  # The form of the dialog asked for (?dialog=), or the refused one that was posted. None is open for what can't be done:
  # the tab says why. One that failed with nothing changed starts from what it asked for (Retry).
  def disk_form
    return @disk_form if defined?(@disk_form)

    @disk_form = (asked_disk_form unless disks_blocked)
  end

  # Whether the volumes step can't run now, as DisksController#mount refuses it.
  def volumes_run_refused?
    return @volumes_run_refused if defined?(@volumes_run_refused)

    @volumes_run_refused = ChangeRequest.open_volume_change(@instance.tenant, @instance.name).present? || RebuildRequest.busy_refusal(@instance).present?
  end

  # Where a volume of this name is mounted, for an Add's or an Attach's dialog, which its script keeps up to date.
  def mount_words(name) = safe_join([ "Mounted at ", tag.span("/srv/#{name.presence || '<name>'}", class: "font-mono", data: { mount_path_target: "path" }) ])

  # A disk's id on the page, which its button's and its dialog's are named after.
  def disk_key(row) = row.system? ? "system_disk" : "volume_#{row.volume&.id || "new_#{row.name}"}"

  # What can be done to a disk, in the card's order; none while something holds the instance, or this disk's own change is
  # under way. A volume has Detach after Grow (VOLUME-DELETE-ATTACHED).
  def disk_actions(row)
    return [] if disks_blocked || (!row.system? && row.change)

    grow = DiskAction.new(key: :grow, label: "Grow", path: disks_tab_path(@instance, dialog: "grow", volume: (row.volume.id unless row.system?)), id: "grow_#{disk_key(row)}",
                     said: "Grow #{row.system? ? 'the system disk' : row.name}", reason: disk_reason(row, "grow"))
    return [ grow ] if row.system?

    detach = DiskAction.new(key: :detach, label: "Detach", path: disks_tab_path(@instance, dialog: "detach", volume: row.volume.id), id: "detach_#{disk_key(row)}", said: "Detach #{row.name}", reason: disk_reason(row, "detach"))
    [ grow, detach ].uniq { _1.reason || _1.key } # one reason for both is said once
  end

  # What Retry opens again, or nil: not a change that can still go on from its own page.
  def disk_retry(actions, status) = (actions.find { _1.key == status.action && _1.reason.nil? } unless status.action == :detach && status.change.plan_again?)

  def disk_dialog(form)
    problems = form.errors[:base]
    case form
    when ResizeRequest
      DiskDialog.new(title: "Grow #{@instance.name}'s system disk", button: "Grow", scope: :resize_request, url: grow_disk_instance_path(@instance), opener: "grow_system_disk",
                     problems:, field: :disk_gb, now: form.current[:disk_gb], floor: form.current[:disk_gb])
    when VolumeChangeRequest
      DiskDialog.new(title: "Grow #{form.volume.name}", button: "Grow", scope: :volume_change_request, url: grow_attached_volume_instance_path(@instance, volume_id: form.volume_id),
                     opener: "grow_volume_#{form.volume_id}", problems:, field: :size_gb, now: form.volume.size_gb, floor: form.floor_gb)
    else volume_dialog(form, problems + form.errors[:instance_id])
    end
  end

  # A move of service data (MOUNT-MOVE; mockups mount-move*.html) -------------------------------------------------------

  # The move that applies now, which every other action waits for, or nil. (InstanceDisks reads the instance's disks; this
  # is asked on every tab.)
  def data_moving = defined?(@data_moving) ? @data_moving : (@data_moving = DataMoveHold.applying(@instance.tenant, @instance.name))

  # Its move's words, on PostgreSQL's tab.
  def data_moving_page = (@data_moving_page ||= DataMovePage.new(data_moving, ChangeSteps.new(data_moving).to_a))

  def data_moving_heading
    page = data_moving_page
    return "PostgreSQL is stopped" if page.down?

    page.cancel? ? "The move of its data to #{page.from} is being cancelled" : "Its data is moving to #{page.to}"
  end

  # "18 of 41 GB copied", or what else it does, or nil.
  def data_moving_doing = data_moving_page.aside || data_moving_page.copied&.then { "#{_1} copied" }

  # In place of what would replace or change PostgreSQL's data after a move stopped, or nil (DataMoveHold).
  def data_move_stopped
    return if DataMoveHold.refusal(@instance.tenant, @instance.name, stopped: true).nil? || data_moving

    tag.span(safe_join([ link_to("Finish the move", change_request_path(DataMoveHold.unfinished(@instance.tenant, @instance.name))), " first" ]), class: "act-why")
  end

  def mount_move = (@mount_move ||= MountMoveRequest.new(instance: @instance, to: MountMoveRequest::ANYWHERE))

  # Whether this is data that Move is for: another service's is listed without it.
  def movable?(held) = held.placed && MountMoveRequest::MOVABLE.fetch(held.role, []).include?(held.input)

  # Why Move isn't there, as Blocked, or nil.
  def mount_move_blocked
    return @mount_move_blocked if defined?(@mount_move_blocked)

    @mount_move_blocked = mount_move.blocked
  end

  # Whether there is a dialog: not while the line says how a move goes.
  def data_move_offered? = mount_move_blocked.nil? && !instance_disks.data_move&.under_way?

  # "41 GB", as PostgreSQL's own is read, or nil for another's.
  def held_size(held) = (DataMovePage.size(mount_move.bytes) if movable?(held) && mount_move.bytes)

  def held_icon(held) = held.role == "postgres" ? :database : :services

  # A data line's words while its move is under way.
  def data_move_words(move)
    return cancel_words(move) if move.page&.cancel?

    case move.state
    when :backing_up then "Backing up before it moves to #{move.to}"
    when :proposing then "Moving to #{move.to}, getting ready"
    when :waiting then "The move to #{move.to} is ready for your approval"
    else "Moving to #{move.to}, #{data_move_doing(move.page)}"
    end
  end

  # "18 of 41 GB copied", "checking the copy", "waiting for web-run", "PostgreSQL is stopped".
  def data_move_doing(page)
    return "#{page.service} is stopped" if page.down?

    page.aside&.downcase_first || (page.copied ? "#{page.copied} copied" : "starting")
  end

  def cancel_words(move)
    { proposing: "Cancelling the move to #{move.page.from}, getting ready", waiting: "Cancelling the move to #{move.page.from} is ready for your approval" }.fetch(move.state, "Cancelling the move to #{move.page.from}")
  end

  def data_move_failure(move)
    return move.run.failure_said.to_s.include?(MountMoveRequest::NOT_OPENED) ? "The backup succeeded, but the move to #{move.to} wasn't opened." : "The backup failed, so nothing moved." unless move.change
    return lost_words("the move") if move.change.start_lost?
    return "Cancelling the move to #{move.page.from} failed. #{move.page.now}" if move.page.cancel?

    "The move to #{move.to} failed. #{move.page.now}"
  end

  # Why an old copy can't be removed now, in a sentence, or nil.
  def old_copy_blocked
    DataMoveHold.refusal(@instance.tenant, @instance.name) || ("Start #{@instance.name} first." unless @instance.running?)
  end

  # The old copy whose Remove was asked for (?dialog=remove_copy&copy=<change>), or nil.
  def asked_old_copy = (instance_disks.all_old_copies.find { _1.key == params[:copy].to_s && !_1.removing? } if params[:dialog] == "remove_copy" && old_copy_blocked.nil?)

  # "the system disk, from before the move on 24 December".
  def old_copy_place(copy) = "#{DataMovePage.disk(copy.change.data_move['from'])}, from before the move on #{old_copy_date(copy)}"

  def old_copy_date(copy)
    local_time_words(copy.kept_at, :day_month)
  end

  # A status line's words while a disk's change is under way.
  def disk_progress(status)
    grown = grown_words(status) if status.action == :grow
    if status.state == :waiting
      return "#{{ grow: "Grow#{grown}", add: 'Adding it', attach: 'Attaching it', detach: 'Detaching it', delete: 'Deleting it' }.fetch(status.action)} is ready for your approval"
    end

    "#{{ grow: 'Growing', add: 'Adding', attach: 'Attaching', detach: 'Detaching', delete: 'Deleting' }.fetch(status.action)}#{grown}…#{' getting ready' if status.state == :proposing}"
  end

  # A failed one in one sentence: what state it left the disk, or the instance, in. A volume's Grow has the worker's own
  # record of an instance it shut down and hasn't turned on again; any other change says only that it was to turn it off.
  def disk_failure(row, status)
    what = { grow: "grow", add: "add", attach: "attach", detach: "detach", delete: "delete" }.fetch(status.action)
    return lost_words("the #{what}") if status.unchanged? && status.change.start_lost?
    return "The detach stopped. #{DetachPage.new(status.change).now}" if status.action == :detach && status.change.touched_at
    return "The #{what} failed. #{row.system? ? 'The disk' : row.name} was not changed." if status.unchanged?

    off = status.change.kind == "volume_grow" ? status.change.volume_powered_off_at : status.change.needs_power_off
    off ? "The #{what} failed, and #{@instance.name} may be off." : "The #{what} didn't finish."
  end

  def failed_add_words(status)
    name = added_volume(status.change).fetch("name")
    return lost_words("#{status.action == :attach ? 'attaching' : 'adding'} #{name}") if status.change.start_lost?

    status.action == :attach ? "Attaching #{name} failed. Nothing was attached." : "Adding #{name} failed. Nothing was added."
  end

  # Whether the change turns the instance off or on, or nil when it does neither. The worker shuts a running instance down
  # to grow a volume, and leaves one that is off as it is (Runs::VolumeSequence). Any change of the VM itself (its system
  # disk, a volume added or attached) ends with Terraform's provider turning it on, and the worker stops one that was off again.
  def disk_power_words(form)
    name = @instance.name
    off = @instance.power_state == "off"
    return off ? "The new space is there once #{name} is on." : "#{name} turns off and on again." if form.is_a?(VolumeChangeRequest)
    return "#{name} is off. This turns it on, then off again." if off

    "#{name} turns off and on again." if form.is_a?(VolumeRequest) && form.powers_off?
  end

  private

  def volume_dialog(form, problems)
    if form.attach?
      return DiskDialog.new(title: "Attach a volume to #{@instance.name}", button: "Attach", scope: :volume_request, url: attach_volume_instance_path(@instance), opener: "attach_volume",
                            problems: problems + form.errors[:name])
    end

    DiskDialog.new(title: "Add a volume to #{@instance.name}", button: "Add volume", scope: :volume_request, url: add_volume_instance_path(@instance), opener: "add_volume", problems:)
  end

  # Why a disk can't be grown, or detached, now, in a few words, or nil.
  def disk_reason(row, action)
    return VolumeChangeRequest.new(action:, volume_id: row.volume.id).short_refusal unless row.system?

    instance_disks.system_disk.refusal if action == "grow"
  end

  def asked_disk_form
    case params[:dialog]
    when "grow" then params[:volume].present? ? asked_volume_grow : asked_system_grow
    when "detach" then asked_detach
    when "move" then (mount_move if data_move_offered?)
    when "add" then (asked_add unless volumes_blocked)
    when "attach" then (asked_attach unless volumes_blocked)
    end
  end

  def asked_volume = instance_disks.rows.find { !_1.system? && _1.volume&.id.to_s == params[:volume].to_s && _1.change.nil? }

  def asked_detach = (row = asked_volume) && disk_reason(row, "detach").nil? ? VolumeChangeRequest.new(action: "detach", volume_id: row.volume.id) : nil

  def asked_system_grow
    return if instance_disks.system_disk.refusal

    ResizeRequest.new(instance: @instance, disk_only: true, disk_gb: params[:size_gb] || retried(:grow) { _1.files.first.dig("write", "disk_gb") })
  end

  def asked_volume_grow
    row = asked_volume or return
    return if disk_reason(row, "grow")

    failed = instance_disks.status(row)
    VolumeChangeRequest.new(action: "grow", volume_id: row.volume.id, size_gb: params[:size_gb] || (failed.change.grown_to if failed&.unchanged?))
  end

  def asked_add
    added = retried(:add) { added_volume(_1) }.to_h
    VolumeRequest.new(action: "add", instance_id: @instance.id, name: params[:name] || added["name"], size_gb: params[:size_gb] || added["size_gb"])
  end

  def asked_attach
    return if instance_disks.attachable.empty?

    path = retried(:attach) { added_volume(_1)["path"] }
    chosen = instance_disks.attachable.find { params[:volume] ? _1.id.to_s == params[:volume].to_s : _1.path == path }
    VolumeRequest.new(action: "attach", instance_id: @instance.id, volume_id: (chosen || (instance_disks.attachable.sole if instance_disks.attachable.one?))&.id)
  end

  # What the change that failed asked for, when nothing was changed.
  def retried(action)
    failed = action == :grow ? instance_settings.status(:grow) : instance_disks.failed_add
    yield failed.change if failed&.action == action && failed.unchanged?
  end

  # An Add's or an Attach's own volume: the last its instance file has.
  def added_volume(change) = change.files.first.dig("write", "volumes").last

  def grown_words(status)
    size = status.change.kind == "volume_grow" ? status.change.grown_to : status.change.files.first.dig("write", "disk_gb")
    " to #{size} GB"
  end
end
