# Disks (VOLUME-DISKS, FR-7.1, FR-2.3; mockups disks.html, disks-dialogs.html, disks-states.html): every current
# instance's system disk and every volume, attached or not (Volume, as the roots' last plans found them), with use and
# fill dates from the daily size check (SizeSample), narrowed by a search, an Instance filter and All / Attached /
# Unattached, and the instances' samples as CSV. Grow opens a resize of the system disk alone (ResizeRequest with
# disk_only); Add volume and Attach open a volume change (VolumeRequest); each is approved like any resize. While a
# volume's change is open, its row says Adding or Attaching, linked to its pull request.
class DisksController < ApplicationController
  include ConfirmsName

  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_volume_change, only: :delete_volume
  # Deleting a volume takes its name typed and a fresh second factor (ADR 0017), checked before anything else.
  before_action -> { refuse_unconfirmed_name(@volume_change.volume&.name.to_s, action: :index) unless name_confirmed?(@volume_change.volume&.name) }, only: :delete_volume
  require_second_factor "delete_volume", fresh: true, only: :delete_volume

  SHOW = %w[all attached unattached].freeze

  def index
    load_rows
    respond_to do |format|
      format.html do
        @grow = grow_request(params[:grow])
        @volume = volume_request
        @volume_change = volume_change_request
      end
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

  # Add a volume, or attach an unattached one. A refused one shows its dialog again, with the reason.
  def volume
    form = params[:volume_request].is_a?(ActionController::Parameters) ? params[:volume_request].permit(:action, :instance_id, :name, :size_gb, :volume_id) : {}
    @volume = VolumeRequest.new(**form.to_h.symbolize_keys)
    change = @volume.submit!(actor: Current.operator)
    if change
      words = @volume.attach? ? "Attaching #{@volume.volume_name} to #{@volume.instance.name}" : "Adding #{@volume.volume_name} to #{@volume.instance.name}"
      return redirect_to(change_request_path(change), notice: "#{words}. The worker is opening the pull request and planning it.")
    end

    load_rows
    render :index, status: :unprocessable_content
  end

  # Grow a volume: a larger size only. A refused one shows its dialog again, with the reason.
  def grow_volume
    form = params[:volume_change_request].is_a?(ActionController::Parameters) ? params[:volume_change_request].permit(:size_gb) : {}
    @volume_change = VolumeChangeRequest.new(action: "grow", volume_id: params[:id], **form.to_h.symbolize_keys)
    submit_volume_change("Growing")
  end

  # Delete a volume, its name typed and a fresh second factor given (both checked before this runs).
  def delete_volume = submit_volume_change("Deleting")

  # Runs the volumes step on an instance again (VOLUME-DISKS): from a failed run's page, and Grow filesystem on Disks (owner, 2026-12-21).
  def mount
    instance = Instance.current.find(params[:id])
    # Not while a volume change is open on it: a Delete may have unmounted its volume, or a Grow be shutting it down.
    if (open = ChangeRequest.open_volume_change(instance.tenant, instance.name))
      return redirect_to(disks_path(instance: instance.name), alert: "Change ##{open.id} (#{open.title}) is open on #{instance.name}: run the volumes step once it is done.")
    end

    # Nor while a rebuild holds it, whose own volumes run comes first (VOLUME-REBUILD; review of #359).
    if (busy = RebuildRequest.busy_refusal(instance))
      return redirect_to(disks_path(instance: instance.name), alert: "The volumes step wasn't started: #{busy}")
    end

    run = Runs.mount_volumes!(tenant: instance.tenant, name: instance.name, actor: Current.operator)
    return redirect_to(run_path(run), notice: "Mounting #{instance.name}'s volumes again.") if run

    redirect_to(disks_path(instance: instance.name), alert: "The volumes step on #{instance.name} is already running.")
  end

  private

  def load_volume_change
    load_rows
    @volume_change = VolumeChangeRequest.new(action: "delete", volume_id: params[:id])
  end

  def submit_volume_change(verb)
    change = @volume_change.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "#{verb} #{@volume_change.volume.name}. The worker is opening the pull request and planning it.") if change

    load_rows
    render :index, status: :unprocessable_content
  end

  # A refused code shows the Delete dialog again, with the reason.
  def second_factor_refused(result)
    return super unless action_name == "delete_volume"

    render :index, status: (result.status == :locked ? :too_many_requests : :forbidden)
  end

  # Grow (?grow_volume=<id>) or Delete (?delete_volume=<id>) of a volume listed.
  def volume_change_request
    [ %w[grow grow_volume], %w[delete delete_volume] ].each do |action, param|
      next if params[param].blank?

      volume = Volume.current.find_by(id: params[param]) or return nil
      return VolumeChangeRequest.new(action:, volume_id: volume.id)
    end
    nil
  end

  def load_rows
    instances = Instance.current.to_a
    @instance_names = instances.map(&:name).uniq.sort
    @filters = { q: params[:q].to_s.strip.first(100).presence, instance: params[:instance].presence_in(@instance_names), show: params[:show].presence_in(SHOW - [ "all" ]) }
    sizes = SizeSample.disks_by_instance(tenants: instances.map(&:tenant).uniq, names: instances.map(&:name).uniq)
    by_key = instances.index_by { [ _1.tenant, _1.name ] }
    filesystems = ->(instance) { instance ? sizes.fetch([ instance.tenant, instance.name ], []) : [] }
    system = instances.map { helpers.system_disk_row(_1, filesystems.(_1)) }
    current_volumes = Volume.current.order(:name, :path).to_a
    pending, taken = pending_volume_rows(by_key, current_volumes)
    # The services using each attached volume, which disable its Delete: every instance's recorded services, read once.
    services = InstanceService.where(tenant: instances.map(&:tenant).uniq, name: instances.map(&:name).uniq).index_by { [ _1.tenant, _1.name ] }
    catalog = Volume.recorded_catalog
    # Those whose Delete can't work while they are attached (VOLUME-DELETE-ATTACHED): a reason takes its place.
    @undetachable = current_volumes.select { _1.instance_name && VolumeChangeRequest.new(action: "delete", volume_id: _1.id).undetachable? }.to_set(&:id)
    @volume_users = current_volumes.select(&:instance_name).to_h { [ _1.id, Volume.users(services[[ _1.tenant, _1.instance_name ]]&.services, _1.mount, catalog) ] }
    # The Service data column (VOLUME-ROLES): what each disk holds of its instance's services, by the catalog's names.
    @volume_data = @volume_users.transform_values { Volume.user_labels(_1, catalog) }
    @system_data = services.transform_values { |row| Volume.placements(row.services, catalog).filter_map { |volume, label| label if volume.nil? } }
    # A Grow on an instance that was off left the volume's filesystem as it was (owner, 2026-12-21): the row says so while
    # the volume is attached, the latest Grow's mark by the volume's path, which a tenant move or rename keeps.
    ungrown = ChangeRequest.where(kind: "volume_grow").where.not(filesystem_ungrown_at: nil).order(:id).index_by(&:volume_path)
    @ungrown = current_volumes.select { _1.instance_name && ungrown.key?(_1.path) }.to_h { [ _1.id, ungrown[_1.path] ] }
    changing = ChangeRequest.pending.where(kind: ChangeRequest::VOLUME_CHANGE_KINDS).order(:id).index_by { [ _1.root, _1.volume_path ] }
    # Unattached volumes an open request attaches to the instance it creates (VOLUME-DISKS part 4).
    requesting = ChangeRequest.pending.where(kind: "request").where("jsonb_array_length(files) > 1").order(:id).each_with_object({}) do |change, found|
      Array(change.files.first.dig("write", "volumes")).each { found[[ change.root, _1["path"] ]] = change }
    end
    kept = current_volumes.reject { taken.include?([ _1.tenant, _1.path ]) }.filter_map do |volume|
      instance = volume.instance_name && by_key[[ volume.tenant, volume.instance_name ]]
      next unless instance || volume.volumes_file

      row = helpers.volume_row(volume, instance, filesystems.(instance))
      next row.with(state: "attaching", change: requesting[[ volume.tenant, volume.path ]]) if volume.instance_name.nil? && requesting.key?([ volume.tenant, volume.path ])

      change = changing[[ volume.tenant, volume.path ]]
      change ? row.with(state: change.kind == "volume_grow" ? "growing" : "deleting", change:) : row
    end
    rows = (system + kept + pending).sort_by { |row| [ row.instance ? 0 : 1, row.instance&.name.to_s, row.instance&.tenant.to_s, system_row?(row) ? "" : row.name ] }.select { matches?(_1) }
    @counts = { "all" => rows.size, "attached" => rows.count { _1.instance }, "unattached" => rows.count { _1.instance.nil? } }
    @rows = rows.select { @filters[:show].nil? || (@filters[:show] == "attached") == _1.instance.present? }
    @measured_at = rows.filter_map { _1.filesystem&.latest&.taken_at }.max
  end

  def system_row?(row) = row.is_a?(DisksHelper::DiskRow)

  # Rows for the volumes open changes add or attach, and the unattached volumes those attaches take ([tenant, path]): a
  # change's new volume is one its instance file has that its instance doesn't yet.
  def pending_volume_rows(by_key, current_volumes)
    rows, taken = [], []
    attached = current_volumes.select(&:instance_name).group_by { [ _1.tenant, _1.instance_name ] }
    ChangeRequest.pending.where(kind: ChangeRequest::VOLUME_KINDS).order(:id).each do |change|
      instance = by_key[[ change.root, change.instance_name ]] or next
      have = attached.fetch([ change.root, instance.name ], []).map(&:path)
      Array(change.files.first.dig("write", "volumes")).reject { have.include?(_1["path"]) }.each do |added|
        taken << [ change.root, added["path"] ] if change.kind == "volume_attach"
        rows << DisksHelper::VolumeRow.new(name: added["name"], instance:, volume: nil, size_gb: added["size_gb"], filesystem: nil,
                                           state: change.kind == "volume_attach" ? "attaching" : "adding", change:)
      end
    end
    [ rows, taken ]
  end

  def matches?(row)
    return false if @filters[:instance] && row.instance&.name != @filters[:instance]

    query = @filters[:q]&.downcase
    return true if query.nil?

    words = system_row?(row) ? [ "system disk" ] : [ row.name, "volume", row.volume&.volumes_file.to_s ]
    [ row.instance&.name.to_s, row.instance&.tenant_label.to_s, row.instance ? row.mount : "", *words ].any? { _1.downcase.include?(query) }
  end

  def grow_request(name)
    instance = @rows.find { system_row?(_1) && _1.instance.name == name }&.instance if name.is_a?(String)
    instance && ResizeRequest.new(instance:, disk_only: true)
  end

  # Add volume (?add=1), for the instance filtered to if any, or Attach (?attach=<volume id>) of an unattached volume.
  def volume_request
    if params[:attach].present?
      volume = Volume.unattached.find_by(id: params[:attach]) or return nil
      return VolumeRequest.new(action: "attach", volume_id: volume.id)
    end
    return nil if params[:add].blank?

    instance = @filters[:instance] && Instance.current.where(name: @filters[:instance]).order(:tenant).first
    VolumeRequest.new(action: "add", instance_id: instance&.id)
  end

  # Every sample in the window of the instances listed, each by its own tenant and name, as the Sizes card's CSV had
  # them with the tenant and instance named: filesystems that are neither a system disk nor a volume, such as /boot/efi,
  # and databases are kept here.
  def csv
    pairs = @rows.filter_map { [ _1.instance.tenant, _1.instance.name ] if _1.instance }.uniq
    return SizeSample.csv([], instance: true) if pairs.empty?

    rows = SizeSample.where([ :tenant, :name ] => pairs).where(taken_at: (Time.current - SizeSample::WINDOW)..).order(:name, :tenant, :taken_at, :kind, :subject).to_a
    SizeSample.csv(rows, instance: true)
  end
end
