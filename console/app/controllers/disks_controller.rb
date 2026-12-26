# Disks (VOLUME-DISKS, INSTANCE-DISKS-TAB, FR-7.1, FR-2.3; NEW-LOOK; mockups disks-v3.html, disks-dialogs.html,
# disks-states.html): every current instance's system disk and every volume, attached or not (DiskList), narrowed by a
# search, an Instance filter, All / System / Volumes, Nearly full and Not attached, and the instances' samples as CSV. An attached disk's name
# opens its instance's Disks tab, where it is changed (InstanceDisksController). An unattached volume has Attach, Grow and
# Delete here; each opens a change, approved like any other. While one is open, the row says which.
class DisksController < ApplicationController
  include ConfirmsName

  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :deleted_already, only: :delete_volume
  before_action :load_volume_change, only: :delete_volume
  # Deleting a volume takes its name typed and a new code (ADR 0017), checked before anything else.
  before_action -> { refuse_unconfirmed_name(@volume_change.volume&.name.to_s, action: :index) unless name_confirmed?(@volume_change.volume&.name) }, only: :delete_volume
  require_second_factor "delete_volume", only: :delete_volume, button: -> { "Delete #{@volume_change.volume.name}" }, back: -> { helpers.disks_list_path(@filters, delete_volume: params[:id]) },
                        words: -> { [ "delete volume #{@volume_change.volume.name}", @volume_change.volume.volumes_file ].compact.join(" from ") },
                        carry: [ ConfirmsName::PARAM, :q, :instance, :kind, :show ]

  # show: what needs a look, those nearly full, or by whether they are attached; attached is an address from before NEW-LOOK.
  SHOW = %w[full unattached attached].freeze
  KINDS = %w[system volume].freeze

  def index
    load_rows
    respond_to do |format|
      format.html do
        to_instance_tab
        next if performed?

        @volume = attach_request
        @volume_change = volume_change_request
      end
      format.csv { send_data(csv, type: "text/csv", filename: @filters[:instance] ? "#{@filters[:instance]}-sizes.csv" : "sizes.csv") }
    end
  end

  # Attach an unattached volume. A refused one shows its dialog again, with the reason. An Add is a form opened before it
  # moved to the instance's tab: it is taken, and a refused one goes on there with what was typed.
  def volume
    form = params[:volume_request].is_a?(ActionController::Parameters) ? params[:volume_request].permit(:action, :instance_id, :name, :size_gb, :volume_id) : {}
    @volume = VolumeRequest.new(**form.to_h.symbolize_keys)
    change = @volume.submit!(actor: Current.operator)
    if change
      words = @volume.attach? ? "Attaching #{@volume.volume_name} to #{@volume.instance.name}" : "Adding #{@volume.volume_name} to #{@volume.instance.name}"
      return redirect_to(change_request_path(change), notice: "#{words}. It needs your approval once it is ready.")
    end
    return refused_add unless @volume.attach?

    load_rows
    render :index, status: :unprocessable_content
  end

  # Grow an unattached volume: a larger size only. A refused one shows its dialog again, with the reason. An attached one's
  # is a form opened before it moved to the instance's tab, as an Add's above.
  def grow_volume
    form = params[:volume_change_request].is_a?(ActionController::Parameters) ? params[:volume_change_request].permit(:size_gb, :accept_warning) : {}
    @volume_change = VolumeChangeRequest.new(action: "grow", volume_id: params[:id], **form.to_h.symbolize_keys)
    submit_volume_change("Growing") do
      if (instance = @volume_change.instance)
        redirect_to helpers.disks_tab_path(instance, dialog: "grow", volume: params[:id], size_gb: @volume_change.size_gb), alert: refused_words(@volume_change)
      end
    end
  end

  # Delete a volume, its name typed and a new code given (both checked before this runs).
  def delete_volume = submit_volume_change("Deleting")

  # Runs the volumes step on an instance again (VOLUME-DISKS): from a failed run's page, and Grow filesystem on Disks (owner, 2026-12-21).
  def mount
    instance = Instance.current.find(params[:id])
    # Not while a volume change is open on it: a Delete may have unmounted its volume, or a Grow be shutting it down.
    if (open = ChangeRequest.open_volume_change(instance.tenant, instance.name))
      return redirect_to(helpers.disks_tab_path(instance), alert: "Change ##{open.id} (#{open.title}) is open on #{instance.name}: run the volumes step once it is done.")
    end

    # Nor while a rebuild holds it, whose own volumes run comes first (VOLUME-REBUILD; review of #359).
    if (busy = RebuildRequest.busy_refusal(instance) || DataMoveHold.refusal(instance.tenant, instance.name))
      return redirect_to(helpers.disks_tab_path(instance), alert: "The volumes step wasn't started: #{busy}")
    end

    run = Runs.mount_volumes!(tenant: instance.tenant, name: instance.name, actor: Current.operator)
    return redirect_to(run_path(run), notice: "Mounting #{instance.name}'s volumes again.") if run

    redirect_to(helpers.disks_tab_path(instance), alert: "The volumes step on #{instance.name} is already running.")
  end

  private

  # Asked again once it is done, from a page opened before: done, with nothing to confirm.
  def deleted_already
    name = VolumeChangeRequest.deleted_name(params[:id]) and redirect_to(disks_path, notice: "#{name} was deleted already.")
  end

  def load_volume_change
    load_rows
    @volume_change = VolumeChangeRequest.new(action: "delete", volume_id: params[:id])
  end

  # The block answers a refused one another way, or leaves it to the dialog.
  def submit_volume_change(verb)
    change = @volume_change.submit!(actor: Current.operator)
    return redirect_to(change_request_path(change), notice: "#{verb} #{@volume_change.volume.name}. It needs your approval once it is ready.") if change
    yield if block_given?
    return if performed?

    load_rows
    render :index, status: :unprocessable_content
  end

  def refused_add
    why = refused_words(@volume)
    return redirect_to(disks_path, alert: "#{why} A volume is added on its instance's Disks tab.") unless @volume.instance

    redirect_to helpers.disks_tab_path(@volume.instance, dialog: "add", name: @volume.name, size_gb: @volume.size_gb), alert: why
  end

  # A refused form's reasons, as sentences.
  def refused_words(form) = "Nothing was done. #{form.errors.map { _1.attribute == :accept_warning ? _1.full_message : _1.message }.uniq.map { "#{_1.delete_suffix('.')}." }.join(' ')}"

  # Addresses from before the tab: a dialog of an attached disk's opens there, whatever the list is narrowed to.
  def to_instance_tab
    if params[:grow].present?
      instance = Instance.current.find_by(name: params[:grow].to_s)
      dialog = { dialog: "grow" }
    elsif params[:grow_volume].present?
      volume = Volume.current.find_by(id: params[:grow_volume].to_s)
      instance = Instance.current.find_by(tenant: volume.tenant, name: volume.instance_name) if volume&.instance_name
      dialog = { dialog: "grow", volume: params[:grow_volume] }
    elsif params[:add].present?
      instance = Instance.current.find_by(name: @filters[:instance]) if @filters[:instance]
      return redirect_to(disks_path(@filters.compact), notice: "Choose an instance: a volume is added on its Disks tab.") unless instance

      dialog = { dialog: "add" }
    end
    redirect_to(helpers.disks_tab_path(instance, **dialog)) if instance
  end

  # Grow (?grow_volume=<id>) or Delete (?delete_volume=<id>) of an unattached volume. An attached one's Delete says why not.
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
    @filters = { q: params[:q].to_s.strip.first(100).presence, instance: params[:instance].presence_in(@instance_names), kind: params[:kind].presence_in(KINDS), show: params[:show].presence_in(SHOW) }
    @disks = DiskList.new(instances, unattached: true)
    rows = @disks.rows.select { matches?(_1) }
    @counts = { nil => rows.size, "system" => rows.count(&:system?), "volume" => rows.count { !_1.system? } }
    rows = rows.select { (@filters[:kind] == "system") == _1.system? } if @filters[:kind]
    @nearly_full, @unattached = rows.count(&:nearly_full?), rows.count { _1.instance.nil? }
    # Those nearly full first, then by instance, as the list has them.
    @rows = rows.select { shown?(_1) }.partition(&:nearly_full?).flatten(1)
    @measured_at = @disks.rows.filter_map { _1.filesystem&.latest&.taken_at }.max
  end

  def shown?(row) = { nil => true, "full" => row.nearly_full?, "unattached" => row.instance.nil?, "attached" => row.instance.present? }.fetch(@filters[:show])

  def matches?(row)
    return false if @filters[:instance] && row.instance&.name != @filters[:instance]

    query = @filters[:q]&.downcase
    return true if query.nil?

    words = row.system? ? [ "system disk" ] : [ row.name, "volume", row.volume&.volumes_file.to_s ]
    [ row.instance&.name.to_s, row.instance&.tenant_label.to_s, row.instance ? row.mount : "", *words ].any? { _1.downcase.include?(query) }
  end

  # Attach (?attach=<volume id>) of an unattached volume.
  def attach_request
    volume = Volume.unattached.find_by(id: params[:attach]) if params[:attach].present?
    volume && VolumeRequest.new(action: "attach", volume_id: volume.id)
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
