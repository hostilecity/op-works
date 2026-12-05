# The size catalog on Settings → Sizes and capacity (P2-SIZES, FR-2.1; mockup sizes.html): add, edit in place, remove.
# Each change is audited; none changes an instance.
class InstanceTypesController < ApplicationController
  def create
    InstanceType.add!(type_params, actor: Current.operator)
    redirect_to sizes_path, notice: "Added #{type_params[:name].to_s.squish}."
  rescue ActiveRecord::RecordInvalid => e
    refuse(new_type: e.record)
  end

  def update
    type = InstanceType.find(params[:id])
    changed = type.change!(type_params, actor: Current.operator)
    redirect_to sizes_path, notice: changed ? "Saved #{type.name}." : "Nothing changed."
  rescue ActiveRecord::RecordInvalid => e
    refuse(editing: e.record)
  end

  def destroy
    type = InstanceType.find(params[:id])
    type.remove!(actor: Current.operator)
    redirect_to sizes_path, notice: "Removed #{type.name}. No instance changed."
  end

  private

  def type_params
    form = params[:instance_type].is_a?(ActionController::Parameters) ? params[:instance_type] : ActionController::Parameters.new
    form.permit(:name, :vcpus, :memory_gb, :disk_gb)
  end

  # Back to the page with what was typed and why it was refused.
  def refuse(new_type: nil, editing: nil)
    @capacity = Capacity.new
    @host = HostCapacity.current
    @types = InstanceType.by_size
    @new_type = new_type
    @editing = editing
    render "sizes/show", status: :unprocessable_content
  end
end
