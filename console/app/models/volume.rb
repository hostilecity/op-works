# A volume (ADR 0017, VOLUME-DISKS): its own disk file, a vsphere_virtual_disk in a tenant's root, as the root's latest
# plan found it (Runs::VolumeSync). Attached: declared by an instance's file, which attaches it (instance_name).
# Unattached: declared alone in a retired instance's volumes_<instance>.tf (volumes_file), kept until it is attached
# again or deleted. A volume gone from git and state is kept with removed_at, for its history.
class Volume < ApplicationRecord
  belongs_to :last_plan_run, class_name: "Run", optional: true

  validates :tenant, :address, :path, :name, :observed_at, presence: true

  scope :current, -> { where(removed_at: nil) }
  scope :unattached, -> { current.where(instance_name: nil) }

  # What each of these takes of the host's disk total, by keys and its file: once, however many roots have it while it moves
  # from one to another. nil for one whose size nothing says.
  def self.reserved(volumes = current, *keys) = volumes.group(*keys, :path).maximum(Arel.sql("GREATEST(declared_gb, recorded_gb)"))

  # Each instance's attached volumes' mounts, by [tenant, instance name], for those among these: what the Disk signal,
  # the disk chip and the disk-fill alert watch beside / (SizeSample.monitored).
  def self.mounts_by_instance(tenants:, names:)
    current.where(tenant: tenants, instance_name: names).order(:name).group_by { [ _1.tenant, _1.instance_name ] }.transform_values { |found| found.map(&:mount) }
  end

  # The services with a path on the volume mounted at mount: [role, input] pairs, from services ({ role => { input =>
  # value } }, a services file's), what a Delete is refused for (owner, 2026-12-19). A path placed on it at install
  # (VOLUME-ROLES: a volume input naming it, which catalog says), and, for a file from before placement, an input naming
  # the mount or a path under it (VOLUME-DISKS part 3), so an install made by hand that way still counts.
  def self.users(services, mount, catalog = recorded_catalog)
    name = mount.delete_prefix("/srv/")
    services.to_h.flat_map do |role, inputs|
      placed = catalog&.entries&.dig(role)&.placements.to_h
      inputs.to_h.filter_map do |input, value|
        on = placed.key?(input) ? value == name : (value.to_s == mount || value.to_s.start_with?("#{mount}/"))
        [ role, input ] if on
      end
    end
  end

  # Why a Delete, or a Detach (done), of the volume mounted at mount is refused, or nil (owner, 2026-12-19): a service with a path on it in
  # any of services_list (Volume.instance_services). Without a recorded catalog, placements can't be read, so any
  # services at all refuse it.
  def self.use_refusal(services_list, mount, catalog = recorded_catalog, done: "deleted")
    if catalog.nil? && services_list.any?(&:present?)
      return "The console hasn't recorded main's service catalog, so it can't tell which services use #{mount}: refresh, then try again"
    end

    found = services_list.flat_map { users(_1, mount, catalog) }.uniq
    "#{users_sentence(found, mount, catalog)}: it can't be #{done} while a service uses it" if found.any?
  end

  # Why none of an instance's volumes can be deleted or detached while a move of its data isn't finished (MOUNT-MOVE), or nil:
  # main may name one disk while the data is on another.
  def self.move_refusal(tenant, name, done: "deleted")
    move = DataMoveHold.unfinished(tenant, name) and "The move of PostgreSQL's data on #{name} isn't finished (change ##{move.id}): no volume of its can be #{done} until it is"
  end

  # Why a volume can't be deleted or detached while an old copy of a service's data is on it (MOUNT-MOVE), or nil.
  def self.kept_refusal(tenant, name, volume, done: "deleted")
    instance = Instance.find_by(tenant:, name:) or return
    kept = ChangeRequest.kept_copies(instance).find { _1.data_move["from"] == volume } or return
    "The copy of its data that #{kept.is_a?(FoundCopy) ? 'a move' : "change ##{kept.id}"} kept is on /srv/#{volume}: it can't be #{done} until that is removed"
  end

  # An instance's services as main has them, as the worker last recorded them, and as an open services change of it
  # writes them, so that a placement and a Delete can't pass each other (review of #354).
  def self.instance_services(tenant, name)
    recorded = InstanceService.find_by(tenant:, name:)&.services
    open = ChangeRequest.pending.find_by(target_path: Generated::ServicesFile.path_for(tenant, name))
    [ recorded, open&.files&.first.to_h&.dig("services", "services") ].compact
  end

  # The catalog as the worker last recorded it from main, or nil before a plan has recorded one.
  def self.recorded_catalog
    StoredCatalog.catalog
  rescue ServiceCatalog::Invalid
    nil
  end

  # "PostgreSQL data directory is on /srv/data": a placed path by its name in the catalog, another input by role and name.
  def self.users_sentence(users, mount, catalog = recorded_catalog) = "#{user_labels(users, catalog).to_sentence} #{users.one? ? 'is' : 'are'} on #{mount}"

  # Each user's words: a placed path by its name in the catalog, another input by role and name.
  def self.user_labels(users, catalog = recorded_catalog)
    users.map { |role, input| catalog&.entries&.dig(role)&.placements.to_h.key?(input) ? catalog.fetch(role).placement_label(input) : "#{role}'s #{input}" }
  end

  # Why the volume name can't be deleted while it is attached to the instance on (VOLUME-DELETE-ATTACHED).
  def self.attached_words(name, on) = "Can't delete yet: volume #{name} is attached to #{on}"

  # Where it mounts on the instance it is attached to (ADR 0017).
  def mount = "/srv/#{name}"

  # The size vSphere has, as the last plan's run read it (Runs::PlanJob#read_volume_sizes), or nil when it isn't known:
  # the provider never reads an attached volume's, so a plan alone has none, or 0 (Runs::TerraformPlan#attached_volumes).
  def real_gb = super&.nonzero?

  # The size shown: vSphere's when known; else, for an attached volume, the one its file declares, and for an unattached
  # one what state records.
  def size_gb = real_gb || (declared_gb if instance_name) || recorded_gb || declared_gb

  # The same for this one (reserved): the larger of git's size and state's, so a grow counts from its merge on.
  def reserved_gb = [ declared_gb, recorded_gb ].compact.max.to_i

  # Terraform's state records a size vSphere doesn't have: a grow that failed on ESXi's lock (VOLUMES-SPIKE quirk 1).
  def stale? = real_gb.present? && recorded_gb.present? && real_gb != recorded_gb

  # As Generated::InstanceFile and Generated::VolumesFile take it, at its declared size.
  # Its own create_directories with it, for good (Generated::InstanceFile.volume_values).
  def file_values = Generated::InstanceFile.volume_values("name" => name, "size_gb" => declared_gb, "path" => path, "create_directories" => create_directories)

  def tenant_label = Tenants::Roots.label(tenant)
end
