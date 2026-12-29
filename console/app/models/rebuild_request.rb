# Rebuild an instance on the current image, keeping its volumes (VOLUME-REBUILD, FR-7.2, ADR 0017; the Settings tab's
# Image card, mockups settings-tab*.html): a change that writes its generated file again with its family's current image and the rebuild marker
# set to the change's own id. modules/vm's replace_triggered_by turns the new marker into a replace of the VM, and only
# the VM: the plan check (Runs::ChangeRequestWork#refuse_rebuild_plan!, Runs::TerraformPlan#rebuild_refusal) refuses
# anything else, any volume's file deleted or replaced, and a new VM whose volumes aren't the old one's at the same
# units. First boot formats only blank disks and mounts by label (opw-volume.sh); once applied, the worker runs the
# volumes step, then its services (Runs::ApplyJob#rebuilt).
#
# Only a VM created from an image can be rebuilt: an imported or moved one's file has no ovf_path to rebuild from.
#
# Owner, 2026-12-21:
# - With a PostgreSQL backup on (backup?), Back up and rebuild starts the instance's backup run (back_up!), which holds
#   the instance from that click (RebuildRequest.backing_up, checked by every change of it); once the backup succeeds the
#   worker opens the change itself, every refusal checked again (Runs::BackupNowJob#open_rebuild). Skipping it takes a
#   second factor and is audited. Without one, there is no backup step.
# - A service whose data is on the system disk doesn't refuse it: the card lists each (data_on_system_disk) and the
#   operator types the instance's name, checked here when the change opens and again at approval
#   (ChangeRequest#rebuild_unconfirmed).
# - A protected instance is refused, and so is the console's own (its shutdown would stop the worker mid-apply).
class RebuildRequest
  include ActiveModel::Model
  include BlocksSetting

  # The backup methods that count as the instance having a backup (owner, 2026-12-21).
  BACKUP_METHODS = %w[pg_dump pgbackrest].freeze
  GATE = "rebuild".freeze
  # How the backup's run says that it opened no rebuild after all (Runs::BackupNowJob); the Image card tells it by this.
  NOT_OPENED = "The backup succeeded, but the rebuild wasn't opened".freeze

  attr_reader :instance, :confirm_name, :gate

  validate :rebuildable
  validate :data_loss_confirmed, if: -> { errors.none? }

  # confirm_name: what the operator typed to confirm losing the data on the system disk. confirmed: the services the
  # card listed as on the system disk, posted with the form (review of #359); confirmed_digest: the same, as a backup
  # run carries it (confirmed_digest). gate: the backup run this rebuild is opened from, which holds the instance until
  # then and so isn't a refusal of its own.
  def initialize(instance:, confirm_name: nil, confirmed: nil, confirmed_digest: nil, gate: nil)
    @instance = instance
    @confirm_name = confirm_name.to_s.gsub(/\A[[:space:]]+|[[:space:]]+\z/, "")
    @confirmed = Array(confirmed).grep(String).map { _1.strip.first(200) }.reject(&:empty?).uniq.first(50)
    @confirmed_digest = confirmed_digest
    @gate = gate
    super()
  end

  # The services the card listed, as a backup run's typed parameter carries them: one identifier, nil for none.
  def self.confirmed_digest(labels) = labels.blank? ? nil : "d#{Digest::SHA256.hexdigest(labels.sort.to_json).first(62)}"

  # Whether the instance has a backup to take first: its PostgreSQL backup on main, by pg_dump or pgBackRest.
  def self.backup?(instance)
    service = InstanceService.for(instance)
    return false unless service&.backup_policy?

    inputs = service.services["backup_agent"]
    inputs.is_a?(Hash) && BACKUP_METHODS.include?(inputs["method"])
  end

  def backup? = self.class.backup?(instance)

  # Whether this rebuild gives the instance its static MAC address (owner, 2026-12-21): its file sets none, as ESXi
  # generated its MAC, so this one time its address may change. Later rebuilds keep the address it gets.
  def new_mac? = generated_values.to_h["mac_address"].blank?

  # The backup run a Back up and rebuild started for the instance, while it is queued or running: it holds the
  # instance, so no other change of it, or of its volumes, opens meanwhile. nil when there is none.
  def self.backing_up(instance)
    Run.where(job_type: "backup_now", state: %w[queued running], root: instance.tenant).where("parameters->>'instance' = ? AND parameters->>'rebuild' = ?", instance.name, GATE)
       .order(:id).first
  end

  # Where the instance's latest rebuild stands, for the Image card, or nil when none is under way or failed: state
  # backing_up (its backup run holds the instance), waiting (its change is planned or waits for approval), rebuilding
  # (applying, or its volumes or services run after the apply), or failed (the backup, opening the change, the change, or
  # a run after it; message says why, run links it). A rebuild applied with its runs done is no longer shown.
  Status = Data.define(:state, :change, :run, :message)

  RUNNING = %i[backing_up waiting rebuilding].freeze

  def under_way? = RUNNING.include?(status&.state)

  # Only this VM's: rebuilds and backup runs since the request that created it (review of #359), never an earlier VM's
  # of the same name.
  def status
    return @status if defined?(@status)

    since = ChangeRequest.creating_request(instance)
    gate = Run.where(job_type: "backup_now", root: instance.tenant).where("parameters->>'instance' = ? AND parameters->>'rebuild' = ?", instance.name, GATE)
    gate = gate.where(created_at: since.created_at..) if since
    gate = gate.order(:id).last
    change = instance.instance_file && self.class.rebuilds(instance).where("id > ?", since&.id.to_i).order(:id).last
    @status = if gate && %w[queued running].include?(gate.state) then Status.new(state: :backing_up, change: nil, run: gate, message: nil)
    elsif gate&.state == "failed" && (change.nil? || change.created_at < gate.created_at)
      Status.new(state: :failed, change: nil, run: gate, message: gate.failed_because)
    elsif change then change_status(change)
    end
  end

  # Its rebuilds, under each name it had (INSTANCE-RENAME).
  def self.rebuilds(instance) = ChangeRequest.through_renames(instance) { |name| Generated::Writer.path_for(instance.tenant, name) }.where(kind: "rebuild")

  # The refusal every other change of the instance gives while its rebuild's backup runs, or nil.
  def self.hold_refusal(instance)
    run = backing_up(instance) or return nil
    "#{instance.name} is being backed up for a rebuild (run ##{run.id}): change it once the rebuild's change is open, or the backup has failed."
  end

  # The refusal of a PostgreSQL restore, upgrade or maintenance run while the instance's rebuild holds it: its backup
  # runs, or its change is open, or not yet followed by its volumes and services runs (review of #359). Or while a switch of
  # maintenance runs on it (INSTANCE-MAINTENANCE); one that is only queued waits its turn behind them. Or nil.
  def self.busy_refusal(instance)
    switch_refusal(instance) || rebuild_refusal(instance)
  end

  def self.rebuild_refusal(instance)
    return hold_refusal(instance) if hold_refusal(instance)

    change = instance.instance_file && ChangeRequest.pending.find_by(kind: "rebuild", target_path: instance.instance_file)
    return "#{instance.name}'s rebuild (change ##{change.id}) is open: run it once the rebuild is done." if change

    status = new(instance:).status
    "#{instance.name} is being rebuilt: run it once its services are applied again." if status&.state == :rebuilding
  end

  def self.switch_refusal(instance)
    switch = Run.where(job_type: "maintenance", state: "running", root: instance.tenant).find_by("parameters->>'instance' = ?", instance.name) or return nil
    "maintenance is being switched on #{instance.name}'s tunnel (run ##{switch.id}): run it once that's done."
  end

  # The applied rebuild whose volumes run Retry may start again (the run page, or the card when it never started):
  # this VM's latest rebuild, when it is id, and only while its new SSH host key isn't trusted yet or its latest volumes
  # run failed (review of #359). nil otherwise.
  def self.retry_change(instance, id)
    status = new(instance:).status or return nil
    change = status.change
    return nil unless change&.applied? && change.id.to_s == id.to_s

    last = change.after_runs.where(job_type: "volumes").order(:id).last
    return nil if last && %w[queued running].include?(last.state)

    change.host_key_retrust_at || last&.state == "failed" ? change : nil
  end

  # Whether another rebuild of the instance was started after change, whatever became of it: a change, or its backup.
  def self.started_since?(instance, change)
    return true if instance.instance_file && rebuilds(instance).exists?(id: (change.id + 1)..)

    new(instance:).status&.then { _1.change.nil? } || false
  end

  # The image it is rebuilt on, as Request instance has it for its family ({ label:, ovf_path: }), or nil.
  def image
    return @image if defined?(@image)

    @image = current&.except(:built_at)
  end

  # The same with when it was built.
  def current
    return @current if defined?(@current)

    @current = (VmRequest.image(family) if family)
  end

  # Its OS family: its image's, else the one family its guest ID names. Never the one said by hand (blocked_by_image).
  def family = instance.image_family

  # Why it can't be rebuilt here, or nil: its message (refusal) for the backup run's log and anything else that tries,
  # its short reason for the Image card, in place of the button.
  def blocked = blocked_by_instance || blocked_by_image || blocked_by_access || blocked_by_change

  # The services whose data a rebuild would lose: a catalog path that isn't placed on a volume, so it is on the system
  # disk, which the rebuild makes again from the image. [labels]; nil while no plan has recorded the catalog.
  def data_on_system_disk
    catalog = StoredCatalog.catalog or return nil
    services = ServicesRequest.new(instance:).current
    services.flat_map { |role, inputs| catalog.entries[role]&.placements.to_h.keys.reject { inputs.to_h[_1].present? }.map { catalog.fetch(role).placement_label(_1) } }
  end

  # The same services by name, as the Image card and the dialog say them: "PostgreSQL's data".
  def services_losing_data
    catalog = StoredCatalog.catalog or return []
    lost = data_on_system_disk.to_a
    ServicesRequest.new(instance:).current.keys.filter_map { |role| catalog.entries[role] }
                   .select { |entry| entry.placements.keys.any? { lost.include?(entry.placement_label(_1)) } }.map(&:title)
  end

  # The names of its volumes, which a rebuild keeps.
  def volumes = Array(generated_values.to_h["volumes"]).map { _1["name"] }

  # Whether it has services, which a rebuild sets up again.
  def services? = ServicesRequest.new(instance:).current.any?

  # Creates the change and starts its propose run, under the request lock. Returns the change, or nil when it can't be
  # rebuilt. Its id is taken first, so the marker the file writes is that id. backup: what came first, for the audit
  # log: the gate's run, "skipped" (with a second factor) or "none" (no backup on).
  def submit!(actor:, skipped: false)
    return nil unless valid?

    RequestLock.hold(self) do
      id = ChangeRequest.connection.select_value("SELECT nextval(pg_get_serial_sequence('change_requests', 'id'))").to_i
      # Its static MAC address, kept; an instance whose MAC ESXi generated gets one now, once (owner, 2026-12-21).
      mac = generated_values["mac_address"].presence || MacAddress.allocate!(tenant: instance.tenant, name: instance.name)
      values = generated_values.merge("image_ovf" => image[:ovf_path], "rebuild" => id.to_s, "mac_address" => mac)
      lost = confirmed_lost
      backup = if gate then "run #{gate.id}" elsif skipped then "skipped" else "none" end
      ChangeRequest.propose!(id:, root: instance.tenant, title: "Rebuild #{instance.name} in #{instance.tenant_label} on #{image[:label]}".first(120),
                             files: [ { "write" => values }, *InstanceKey.files_for(instance) ], actor:, kind: "rebuild", rebuild_data_lost: lost,
                             audit: { "image" => image[:ovf_path], "backup" => backup, "data_lost" => lost }.compact)
    end
  end

  # Back up and rebuild: starts the instance's backup run, which holds it, under the request lock. Returns the run, or
  # nil when it can't be rebuilt or a backup runs for it already (errors say which).
  def back_up!(actor:)
    return nil unless valid?
    return refused("#{instance.name} has no PostgreSQL backup on main: rebuild it without one.") unless backup?
    unless Integration.for("vm_access").set_up? && Integration.for("backup_bucket").set_up?
      return refused("Set up Instance access and the Backup bucket in Settings, Integrations first.")
    end

    RequestLock.hold(self) do
      run = Runs.back_up_now!(tenant: instance.tenant, name: instance.name, actor:, rebuild: GATE, confirm_name: (instance.name if confirm_name == instance.name),
                              confirmed_data: self.class.confirmed_digest(data_on_system_disk))
      run || refused("A backup of #{instance.name} is running already: rebuild once it ends.")
    rescue Runs::Rebooting => e
      refused(e.message)
    end
  end

  private

  def blocked_by_instance
    name = instance.name
    return block_absent("#{name} isn't created yet: rebuild it once main is applied.", "rebuilt") unless instance.in_state && instance.in_git && instance.instance_file
    return block("#{name} is protected: it can't be rebuilt. Unprotect it first (an audited change).", "Protected: can't be rebuilt", lasting: true) if instance.protected
    return block("#{name} runs the console: rebuilding it would stop the worker mid-apply.", "Runs this console: can't be rebuilt", lasting: true) if MoveRequest.console_vm?(instance)

    return if generated_values

    block("Its file is hand-written: convert it to the generated form in a pull request whose plan shows no changes, then rebuild here.", "Managed by hand: can't be rebuilt here", lasting: true)
  end

  def blocked_by_image
    name = instance.name
    return block("#{name} wasn't created from an image (imported or moved): there is no image to rebuild it from.", "Not created from an image: can't be rebuilt", lasting: true) if generated_values["image_ovf"].blank?
    # Chosen by hand (Instance#choose_system!), which its image or guest ID contradicts: a rebuild would replace its system.
    if family && instance.family && instance.family != family
      said, found = [ instance.family, family ].map { ImageFamilies[_1]&.label || _1 }
      return block("#{name} is said to run #{said}, but its #{instance.image ? 'image' : 'guest ID'} is #{found}'s: it can't be rebuilt until they agree.", "Said to run #{said}, but its #{instance.image ? 'image' : 'guest ID'} is #{found}'s")
    end
    return block("#{name}'s OS family isn't known: there is no current image to rebuild it on.", "No image for its operating system", :images) unless image
    unless image[:ovf_path].to_s.match?(Generated::InstanceFile::IMAGE)
      return block("#{image[:label] || 'The current image'} isn't a console image: rebuild once one is promoted.", "[Promote an image] first", :images)
    end
    if instance.disk_count.to_i > 1 + volumes.size
      return block("#{name} has disks its file doesn't declare: rebuild it in a pull request.", "Has [disks] the console doesn't manage", :disks)
    end
    return unless (mac = generated_values["mac_address"].presence) && !Generated::InstanceFile::MAC_ADDRESS.match?(mac.to_s)

    message = "Its file sets the MAC address #{mac}, outside ESXi's static range: ESXi wouldn't power the new instance on. Fix it in a pull request, then rebuild."
    block(message, "Its MAC address can't be used: fix it by hand first")
  end

  # Its new disk gets the console's own key (Runs::ConsoleKey): without one the console couldn't sign in to it again.
  def blocked_by_access
    why = Integrations::InstanceAccess.refusal or return
    block("#{why}. Set it up in Settings, Integrations, then rebuild #{instance.name}.", "Set up [Instance access] first", :vm_access)
  end

  def blocked_by_change
    name = instance.name
    return block_open("#{name} already has a change waiting (##{pending_change.id}): finish it first.", pending_change) if pending_change
    return block_open("Change ##{services_change.id} for #{name}'s services is still open: finish it first.", services_change) if services_change
    waiting = blocked_by_unfinished_move || blocked_by_tidy || blocked_by_hold([ instance.tenant ])
    return waiting if waiting
    if (run = self.class.backing_up(instance)) && run != gate
      return block("#{name} is being backed up for a rebuild already (run ##{run.id}): the worker opens the change once the backup succeeds.", "[Being backed up] for a rebuild", run)
    end
    return unless data_on_system_disk.nil? && services?

    block("Its services can't be checked until a plan records the catalog from main: Refresh on Instances, then rebuild.", "Refresh first: its services aren't read yet")
  end

  def change_status(change)
    case change.state
    when "proposing", "waiting_for_approval" then Status.new(state: :waiting, change:, run: nil, message: nil)
    when "applying" then Status.new(state: :rebuilding, change:, run: change.apply_run, message: nil)
    when "failed" then (Status.new(state: :failed, change:, run: change.latest_run, message: ChangePage.new(change).because) unless change.dismissed?)
    when "applied"
      after = change.after_runs.order(:id).last
      if after && %w[queued running].include?(after.state) then Status.new(state: :rebuilding, change:, run: after, message: nil)
      elsif after&.state == "failed" then Status.new(state: :failed, change:, run: after, message: after.failed_because)
      elsif after.nil? && change.host_key_retrust_at
        Status.new(state: :failed, change:, run: nil, message: "its volumes run, which trusts the new instance's SSH host key, didn't start.")
      end
    end
  end

  # What the change records as confirmed lost: the services the card listed (or, from a backup run, those it listed at
  # the click, which the digest matched), when anything is on the system disk.
  def confirmed_lost
    lost = data_on_system_disk.presence or return nil
    @confirmed_digest ? lost : @confirmed.presence
  end

  def refused(message)
    errors.add(:base, message)
    nil
  end

  # Typing the instance's name confirms losing what is on its system disk (owner, 2026-12-21), and only what the card
  # listed: a service on the system disk that it didn't list refuses (review of #359).
  def data_loss_confirmed
    lost = data_on_system_disk
    return if lost.blank?
    return errors.add(:base, "Type #{instance.name} to confirm that rebuilding loses the data on its system disk.") unless confirm_name == instance.name

    unlisted = @confirmed_digest ? (lost unless self.class.confirmed_digest(lost) == @confirmed_digest) : lost - @confirmed
    return if unlisted.blank?

    errors.add(:base, "#{unlisted.to_sentence} #{unlisted.one? ? 'is' : 'are'} on the system disk too, which the confirmation didn't cover: look again, then rebuild.")
  end

  def generated_values
    return @generated_values if defined?(@generated_values)

    @generated_values = ChangeRequest.generated_values(instance)
  end

  def pending_change
    return @pending_change if defined?(@pending_change)

    @pending_change = ChangeRequest.pending_for(instance)
  end

  def services_change = ServicesRequest.new(instance:).pending_change

  # The instance too: what it is said to run may have changed since it was read (Instance#choose_system!, UBI-REQUEST).
  def reset_checks
    instance.reload
    %i[@generated_values @pending_change @image].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end

  def rebuildable
    reason = refusal || (InstanceKey::NOBODYS % instance.name if instance.deploy_key&.fetch("stranger", nil))
    errors.add(:base, reason) if reason
  end
end
