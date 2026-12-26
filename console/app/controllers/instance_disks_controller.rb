# The Disks tab's changes (INSTANCE-DISKS-TAB, FR-7.1, FR-2.3; mockups instance-disks*.html): grow the instance's system
# disk or one of its volumes, detach one, add a volume, attach an unattached one. Each opens the change it always has (ResizeRequest
# with disk_only, VolumeChangeRequest, VolumeRequest), approved like any other. The instance is the address's, never a
# field's. A refused form shows its dialog again on the tab, saying why.
class InstanceDisksController < ApplicationController
  before_action :load_instance
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  # A refusal shows the instance's page again: its partials are the instances' (instances/show).
  def self.local_prefixes = [ controller_path, "instances" ]
  private_class_method :local_prefixes

  # The system disk. Disks' own form posts here too, from a page open since before the tab.
  def grow
    submit(ResizeRequest.new(instance: @instance, disk_only: true, **fields(:resize_request, :disk_gb, :accept_warning)), "Growing #{@instance.name}'s system disk", dialog: "grow")
  end

  def grow_volume
    volume = Volume.current.find_by!(id: params[:volume_id], tenant: @instance.tenant, instance_name: @instance.name)
    submit(VolumeChangeRequest.new(action: "grow", volume_id: volume.id, **fields(:volume_change_request, :size_gb, :accept_warning)), "Growing #{volume.name}", dialog: "grow", volume: volume.id)
  end

  # Keeps the volume's file (VOLUME-DELETE-ATTACHED).
  def detach
    volume = Volume.current.find_by!(id: params[:volume_id], tenant: @instance.tenant, instance_name: @instance.name)
    submit(VolumeChangeRequest.new(action: "detach", volume_id: volume.id), "Detaching #{volume.name} from #{@instance.name}", dialog: "detach", volume: volume.id)
  end

  def add
    form = VolumeRequest.new(action: "add", instance_id: @instance.id, **fields(:volume_request, :name, :size_gb, :accept_warning))
    submit(form, "Adding #{form.volume_name} to #{@instance.name}", dialog: "add")
  end

  def attach
    form = VolumeRequest.new(action: "attach", instance_id: @instance.id, **fields(:volume_request, :volume_id))
    submit(form, "Attaching #{form.volume_name} to #{@instance.name}", dialog: "attach")
  end

  # Moves PostgreSQL's data to another of the instance's disks (MOUNT-MOVE; mockup mount-move-dialog.html). With a backup set
  # up, that comes first, and its run opens the change once it succeeded; without one, the change opens now. So does one
  # that takes a stopped move back: the data is there.
  def move_data
    choice = fields(:mount_move_request, :to)[:to].presence
    form = MountMoveRequest.new(instance: @instance, to: (choice unless choice == MountMoveRequest::SYSTEM_DISK))
    return refused_move(form) { form.errors.add(:to, "Choose a disk") } unless choice
    return submit(form, "Moving PostgreSQL's data to #{DataMovePage.disk(form.to)}", dialog: "move") if form.taken_back? || !form.backup?
    return refused_move(form) unless form.back_up!(actor: Current.operator)

    redirect_to helpers.disks_tab_path(@instance), notice: "Backing up #{@instance.name} first. The move needs your approval after that."
  end

  # Removes the old copy that a move kept: confirmed in its dialog, with no approval, as a run of its own.
  def remove_old_copy
    change = helpers.instance_disks.all_old_copies.find { _1.key == params[:change_id] }&.change
    return redirect_to(helpers.disks_tab_path(@instance), notice: "That old copy is gone already.") unless change
    if (why = helpers.old_copy_blocked)
      return redirect_to(helpers.disks_tab_path(@instance), alert: "Nothing was removed: #{why}")
    end

    run = Runs.remove_old_copy!(change:, actor: Current.operator)
    redirect_to helpers.disks_tab_path(@instance), **(run ? { notice: "Removing the old copy." } : { alert: "An old copy is being removed already." })
  end

  # Grows its root filesystem to the disk (SYSTEM-DISK-GROW): from the system disk's card, a failed run's page or its
  # change's. Not while a volume's change or a rebuild holds the instance, as the volumes step.
  def grow_filesystem
    if (open = ChangeRequest.open_volume_change(@instance.tenant, @instance.name))
      return redirect_to(helpers.disks_tab_path(@instance), alert: "Change ##{open.id} (#{open.title}) is open on #{@instance.name}: grow its filesystem once it is done.")
    end
    if (busy = RebuildRequest.busy_refusal(@instance) || DataMoveHold.refusal(@instance.tenant, @instance.name))
      return redirect_to(helpers.disks_tab_path(@instance), alert: "Its filesystem wasn't grown: #{busy}")
    end

    # Swap moves only from a page that said so: until its disk was read, the first press reads it and stops before that.
    run = Runs.grow_system_disk!(tenant: @instance.tenant, name: @instance.name, actor: Current.operator, keep_swap: !SystemDisk.new(@instance).moves_swap?)
    redirect_to helpers.disks_tab_path(@instance), **(run ? { notice: "Growing #{@instance.name}'s filesystem." } : { alert: "#{@instance.name}'s filesystem is already being grown." })
  end

  private

  def load_instance
    @instance = Instance.current.find(params[:id])
    @planning_run = Run.where(job_type: "plan", state: %w[queued running], root: @instance.tenant).order(:id).last
    @planning = @planning_run.present?
    @rebuild = RebuildRequest.new(instance: @instance)
  end

  def fields(scope, *names)
    form = params[scope].is_a?(ActionController::Parameters) ? params[scope] : ActionController::Parameters.new
    form.permit(*names).to_h.symbolize_keys
  end

  def submit(form, words, **dialog)
    change = form.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "#{words}. It needs your approval once it is ready.") if change

    show_refused(form, **dialog)
  end

  def refused_move(form)
    yield if block_given?
    show_refused(form, dialog: "move")
  end

  def show_refused(form, **dialog)
    @disk_form = form
    params.merge!(tab: "disks", **dialog)
    render "instances/show", status: :unprocessable_content
  end
end
