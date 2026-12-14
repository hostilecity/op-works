module Generated
  # The one-off conversion of VM-ONE-SHAPE (ADR 0023 point 9), run by bin/rails vms:convert_one_shape on a checkout:
  #
  # - every current instance file in a VM root rendered again with the console's generator from its last values plus
  #   disk_label, read from what the root's last plan found in state (Instance#disk_label, disk[0].label). So every file
  #   calls the one modules/vm, and its checksum is the console's;
  # - every change recorded with an instance file's values and every instance's recorded file values given the label
  #   where they have none, so old changes render the converted form and resizes and moves can use them at once.
  #
  # The label of a value set without one follows from the module its file called then, which fixed the label: one created
  # from an image (image_ovf, modules/vm) has "disk0", any other (modules/vm/imported) vSphere's "Hard disk 1". A file is
  # converted only when live state (the root's last plan) agrees, whatever its values say: exactly one disk, with that
  # label and the file's disk_gb as its size; and the file is exactly what the console would have written from its values
  # before (so nothing but its source and disk_label lines change). Nothing is written
  # unless every file can be, and nothing at all while a change of an instance file is open, since its pull request has
  # the old form. Idempotent: values that have a label keep it.
  class OneShapeConversion
    class Refused < StandardError; end

    Result = Data.define(:written, :changes, :instances)

    # The changes whose pull request writes or deletes an instance file.
    INSTANCE_KINDS = %w[request resize retire move].freeze

    def initialize(root:)
      @root = Pathname(root)
    end

    # The label a value set from before VM-ONE-SHAPE had, by the module its file called.
    def self.label_of(values) = values["image_ovf"].present? ? InstanceFile::CREATED_DISK_LABEL : "Hard disk 1"

    # Raises Refused, writing nothing, when any file can't be converted.
    def call
      raise Refused, "#{@root} has no tf-config/: pass ROOT=<a checkout of op-works> (the console's image holds none)" unless @root.join("tf-config").directory?

      open = ChangeRequest.pending.where(kind: INSTANCE_KINDS).order(:id).first
      raise Refused, "Change ##{open.id} (#{open.title}) is open, and its pull request has the old form: finish or close it first" if open

      planned = files.map { [ _1, rendered(_1) ] }
      planned.reject! { |path, file| path.read == file.content }
      planned.each { |path, file| path.write(file.content) }
      changes, instances = backfill
      Result.new(written: planned.map { |path, _| relative(path) }, changes:, instances:)
    end

    private

    def files = Tenants::Roots.vm.flat_map { |key| @root.join(Tenants::Roots.path(key)).glob("instance_*.tf").sort }

    # The file rendered with its label, checked against the file on disk: already converted, or the console's file from
    # the same values before.
    def rendered(path)
      tenant = Tenants::Roots.key_at(relative(path.dirname))
      name = path.basename(".tf").to_s.delete_prefix("instance_")
      raise Refused, "#{relative(path)} is a symlink: not writing through it" if path.symlink?

      instance = Instance.current.find_by(tenant:, name:)
      values = instance && ChangeRequest.last_generated_values(instance)
      raise Refused, "#{relative(path)} has no values the console generated it from: convert it by hand, or plan #{Tenants::Roots.label(tenant)} first" unless values
      raise Refused, "#{relative(path)} names no DNS zone yet: run bin/rails tenants:convert_dns_zone first" unless values["dns_zone"]

      label = values["disk_label"] || self.class.label_of(values)
      check_state!(instance, label, values["disk_gb"], path)
      values = values.symbolize_keys.merge(tenant:)
      file = InstanceFile.new(**values, disk_label: label)
      existing = path.read
      return file if existing == file.content || Header.wraps?(existing, InstanceFile.new(**values.except(:disk_label)).body)

      raise Refused, "#{relative(path)} isn't the file the console generated from its last values: not converting it"
    end

    # The file against live state, as the root's last plan found it, whatever the values say: exactly one disk, with the
    # label and the size the file would give. modules/vm/imported ignored the disk, so a file's disk_gb may never have
    # matched the real disk; the one shape manages it, and a smaller file would plan a shrink the provider refuses on every
    # plan of the root, a larger one a grow nobody approved. The owner's hand plan of each root (no disk change at all) is
    # the real check; this one only catches what the console already knows.
    def check_state!(instance, label, disk_gb, path)
      file = relative(path)
      raise Refused, "#{file}: its disks are not known; plan #{instance.tenant_label} first" if instance.disk_count.nil?
      raise Refused, "#{file}: its state holds #{instance.disk_count} disks; convert it by hand, in a pull request whose plan shows only moves" unless instance.disk_count == 1
      unless instance.disk_label == label
        raise Refused, "#{file}: its state's disk is labelled #{instance.disk_label.inspect}, not #{label.inspect} as its values give it: convert it by hand"
      end
      return if instance.disk_gb == disk_gb

      raise Refused, "#{file}: its state's disk is #{instance.disk_gb.inspect} GB, not the #{disk_gb} GB its values give it: " \
                     "set the file's disk_gb to state's size first, then run this again"
    end

    # The label into every recorded value set without one. Returns how many changes and instances it gave it to.
    def backfill
      ChangeRequest.transaction do
        changes = ChangeRequest.find_each.count do |change|
          next false unless change.files.any? { _1["write"].is_a?(Hash) && !_1["write"].key?("disk_label") }

          change.update_columns(files: change.files.map { _1["write"].is_a?(Hash) ? _1.merge("write" => labelled(_1["write"])) : _1 })
        end
        instances = Instance.where.not(file_values: nil).find_each.count do |instance|
          !instance.file_values.key?("disk_label") && instance.update_columns(file_values: labelled(instance.file_values))
        end
        [ changes, instances ]
      end
    end

    def labelled(values) = values.key?("disk_label") ? values : values.merge("disk_label" => self.class.label_of(values))

    def relative(path) = path.relative_path_from(@root).to_s
  end
end
