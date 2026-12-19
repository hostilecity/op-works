# Disks (VOLUME-DISKS, FR-7.1, FR-2.3; mockups disks.html, disks-dialogs.html, disks-states.html): every current
# instance's system disk with its use and fill date from the daily size check (SizeSample), narrowed by a search and an
# Instance filter, and its samples as CSV. Grow opens a resize of the disk alone (ResizeRequest with disk_only), approved
# like any resize. Volumes join the list once the vm module has them (VOLUME-DISKS, blocked on the ESXi spike, #142).
class DisksController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  def index
    load_rows
    respond_to do |format|
      format.html { @grow = grow_request(params[:grow]) }
      format.csv { send_data(csv, type: "text/csv", filename: @filters[:instance] ? "#{@filters[:instance]}-sizes.csv" : "sizes.csv") }
    end
  end

  # Grow a system disk: a larger size only. A refused one shows its dialog again, with the reason.
  def grow
    instance = Instance.current.find(params[:id])
    form = params[:resize_request].is_a?(ActionController::Parameters) ? params[:resize_request].permit(:disk_gb, :accept_warning) : {}
    @grow = ResizeRequest.new(instance:, disk_only: true, **form.to_h.symbolize_keys)
    change = @grow.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "Growing #{instance.name}'s system disk. The worker is opening the pull request and planning it.") if change

    load_rows
    render :index, status: :unprocessable_content
  end

  private

  def load_rows
    instances = Instance.current.to_a
    @instance_names = instances.map(&:name).sort
    @filters = { q: params[:q].to_s.strip.first(100).presence, instance: params[:instance].presence_in(@instance_names) }
    sizes = SizeSample.disks_by_instance(tenants: instances.map(&:tenant).uniq, names: instances.map(&:name).uniq)
    @rows = instances.sort_by { [ _1.name, _1.tenant ] }
                     .map { |instance| helpers.system_disk_row(instance, sizes.fetch([ instance.tenant, instance.name ], [])) }
                     .select { matches?(_1) }
    @measured_at = @rows.filter_map { _1.filesystem&.latest&.taken_at }.max
  end

  def matches?(row)
    return false if @filters[:instance] && row.instance.name != @filters[:instance]

    query = @filters[:q]&.downcase
    query.nil? || [ row.instance.name, row.instance.tenant_label, "system disk", row.mount ].any? { _1.downcase.include?(query) }
  end

  def grow_request(name)
    instance = @rows.find { _1.instance.name == name }&.instance if name.is_a?(String)
    instance && ResizeRequest.new(instance:, disk_only: true)
  end

  # Every sample in the window of the instances listed, each by its own tenant and name, as the Sizes card's CSV had
  # them with the tenant and instance named: filesystems that are neither a system disk nor a volume, such as /boot/efi,
  # and databases are kept here.
  def csv
    pairs = @rows.map { [ _1.instance.tenant, _1.instance.name ] }
    rows = SizeSample.where([ :tenant, :name ] => pairs).where(taken_at: (Time.current - SizeSample::WINDOW)..).order(:name, :tenant, :taken_at, :kind, :subject).to_a
    SizeSample.csv(rows, instance: true)
  end
end
