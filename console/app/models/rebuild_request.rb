# Rebuild an instance on the current image, keeping its volumes (VOLUME-REBUILD, FR-7.2, ADR 0017; mockup storage.html's
# Rebuild card): a change that writes its generated file again with its family's current image and the rebuild marker
# set to the change's own id. modules/vm's replace_triggered_by turns the new marker into a replace of the VM, and only
# the VM: the plan check (Runs::ChangeRequestWork#refuse_rebuild_plan!, Runs::TerraformPlan#rebuild_refusal) refuses
# anything else, any volume's file deleted or replaced, and a new VM whose volumes aren't the old one's at the same
# units. First boot formats only blank disks and mounts by label (opw-volume.sh); once applied, the worker runs the
# volumes step, then its services (Runs::ApplyJob#rebuilt).
#
# Only a VM created from an image can be rebuilt: an imported or moved one's file has no ovf_path to rebuild from.
class RebuildRequest
  include ActiveModel::Model

  attr_reader :instance

  validate :rebuildable

  def initialize(instance:)
    @instance = instance
    super()
  end

  # The image it is rebuilt on: its family's promoted one ({ label:, ovf_path: }); before any is, Request instance's
  # configured default for the family it requests; else nil.
  def image
    return @image if defined?(@image)

    promoted = family && Image.default(family)
    @image = if promoted then { label: promoted.version, ovf_path: promoted.ova_path }
    elsif family && family == VmRequest::FAMILY then VmRequest.image.presence
    end
  end

  # Its OS family: its image's, else the one family its guest ID names.
  def family = instance.image&.family || ImageFamilies.by_guest_id[instance.guest_id]

  # Why it can't be rebuilt here, or nil. Shown in place of the button.
  def refusal
    return "#{instance.name} isn't created yet: rebuild it once main is applied." unless instance.in_state && instance.in_git && instance.instance_file
    return "#{instance.name} is protected: it can't be rebuilt. Unprotect it first (an audited change)." if instance.protected
    return "Its file is hand-written: convert it to the generated form in a pull request whose plan shows no changes, then rebuild here." unless generated_values
    return "#{instance.name} wasn't created from an image (imported or moved): there is no image to rebuild it from." if generated_values["image_ovf"].blank?
    return "#{instance.name}'s OS family isn't known: there is no current image to rebuild it on." unless image
    return "#{image[:label] || 'The current image'} isn't a console image: rebuild once one is promoted." unless image[:ovf_path].to_s.match?(Generated::InstanceFile::IMAGE)
    return "#{instance.name} has disks its file doesn't declare: rebuild it in a pull request." if instance.disk_count.to_i > 1 + Array(generated_values["volumes"]).size
    return "#{instance.name} already has a change waiting (##{pending_change.id}): finish it first." if pending_change
    return "Change ##{services_change.id} for #{instance.name}'s services is still open: finish it first." if services_change
    if (tidy = ChangeRequest.pending_tidy_for(instance.name))
      return "#{instance.name}'s move's tidy change (##{tidy.id}) is still open: apply it first."
    end
    if (move = ChangeRequest.untidy_move_of(instance.name))
      return "#{instance.name}'s move (##{move.id}) still has its import and removed files on main: open its tidy change from the move's page and apply it first."
    end
    return ChangeRequest.hold_refusal([ instance.tenant ]) if ChangeRequest.hold_refusal([ instance.tenant ])

    data_refusal
  end

  # The services whose data a rebuild would lose: a catalog path that isn't placed on a volume, so it is on the system
  # disk, which the rebuild makes again from the image. [labels].
  def data_on_system_disk
    catalog = StoredCatalog.catalog or return nil
    services = ServicesRequest.new(instance:).current
    services.flat_map { |role, inputs| catalog.entries[role]&.placements.to_h.keys.reject { inputs.to_h[_1].present? }.map { catalog.fetch(role).placement_label(_1) } }
  end

  # Creates the change and starts its propose run, under the request lock. Returns the change, or nil when it can't be
  # rebuilt. Its id is taken first, so the marker the file writes is that id.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      id = ChangeRequest.connection.select_value("SELECT nextval(pg_get_serial_sequence('change_requests', 'id'))").to_i
      values = generated_values.merge("image_ovf" => image[:ovf_path], "rebuild" => id.to_s)
      ChangeRequest.propose!(id:, root: instance.tenant, title: "Rebuild #{instance.name} in #{instance.tenant_label} on #{image[:label]}".first(120),
                             files: [ { "write" => values } ], actor:, kind: "rebuild", audit: { "image" => image[:ovf_path] })
    end
  end

  private

  def data_refusal
    lost = data_on_system_disk
    return "Its services can't be checked until a plan records the catalog from main: Refresh on Instances, then rebuild." if lost.nil? && ServicesRequest.new(instance:).current.any?
    return nil if lost.blank?

    "#{lost.to_sentence} #{lost.one? ? 'is' : 'are'} on the system disk, which a rebuild makes again from the image: rebuilding would lose that data."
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

  def reset_checks
    %i[@generated_values @pending_change @image].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end

  def rebuildable
    reason = refusal and errors.add(:base, reason)
  end
end
