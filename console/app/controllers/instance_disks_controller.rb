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
    submit(VolumeChangeRequest.new(action: "grow", volume_id: volume.id, **fields(:volume_change_request, :size_gb)), "Growing #{volume.name}", dialog: "grow", volume: volume.id)
  end

  # Keeps the volume's file (VOLUME-DELETE-ATTACHED).
  def detach
    volume = Volume.current.find_by!(id: params[:volume_id], tenant: @instance.tenant, instance_name: @instance.name)
    submit(VolumeChangeRequest.new(action: "detach", volume_id: volume.id), "Detaching #{volume.name} from #{@instance.name}", dialog: "detach", volume: volume.id)
  end

  def add
    form = VolumeRequest.new(action: "add", instance_id: @instance.id, **fields(:volume_request, :name, :size_gb))
    submit(form, "Adding #{form.volume_name} to #{@instance.name}", dialog: "add")
  end

  def attach
    form = VolumeRequest.new(action: "attach", instance_id: @instance.id, **fields(:volume_request, :volume_id))
    submit(form, "Attaching #{form.volume_name} to #{@instance.name}", dialog: "attach")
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

    @disk_form = form
    params.merge!(tab: "disks", **dialog)
    render "instances/show", status: :unprocessable_content
  end
end
