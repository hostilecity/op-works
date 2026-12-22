# Settings → Sizes and capacity (P2-SIZES, FR-2.1; mockup sizes.html): what the host has reserved against the totals an
# operator enters, and the size catalog (InstanceTypesController). Changing a total needs a second factor, since it
# decides what requests may reserve; both are audited.
class SizesController < ApplicationController
  require_second_factor "change_host_capacity", only: :update, words: "change the host's totals", button: "Save totals", back: -> { sizes_path },
                        carry: [ host_capacity: HostCapacity::RESOURCES ]

  def show
    load_page
  end

  def update
    form = params[:host_capacity].is_a?(ActionController::Parameters) ? params[:host_capacity] : ActionController::Parameters.new
    changed = HostCapacity.set!(form.permit(*HostCapacity::RESOURCES).to_h.symbolize_keys, actor: Current.operator)
    redirect_to sizes_path, notice: changed ? "Saved the host's totals." : "Nothing changed."
  rescue ActiveRecord::RecordInvalid => e
    @host_errors = e.record.errors
    @host_typed = e.record
    load_page
    render :show, status: :unprocessable_content
  end

  private

  def load_page
    @capacity = Capacity.new
    @host = HostCapacity.current
    @types = InstanceType.by_size
    @editing = @types.find { _1.id.to_s == params[:edit] } if params[:edit].is_a?(String)
  end
end
