# A volume (ADR 0017, VOLUME-DISKS): its own disk file, a vsphere_virtual_disk in a tenant's root, as the root's latest
# plan found it (Runs::VolumeSync). Attached: declared by an instance's file, which attaches it (instance_name).
# Unattached: declared alone in a retired instance's volumes_<instance>.tf (volumes_file), kept until it is attached
# again or deleted. A volume gone from git and state is kept with removed_at, for its history.
class Volume < ApplicationRecord
  belongs_to :last_plan_run, class_name: "Run", optional: true

  validates :tenant, :address, :path, :name, :observed_at, presence: true

  scope :current, -> { where(removed_at: nil) }
  scope :unattached, -> { current.where(instance_name: nil) }

  # Each instance's attached volumes' mounts, by [tenant, instance name], for those among these: what the Disk signal,
  # the disk chip and the disk-fill alert watch beside / (SizeSample.monitored).
  def self.mounts_by_instance(tenants:, names:)
    current.where(tenant: tenants, instance_name: names).order(:name).group_by { [ _1.tenant, _1.instance_name ] }.transform_values { |found| found.map(&:mount) }
  end

  # The services whose inputs name a path on the volume mounted at mount: [role, input] pairs, from services
  # ({ role => { input => value } }, a services file's). Until VOLUME-ROLES records where a role keeps its data, an input
  # naming the mount or a path under it (VOLUME-DISKS part 3): what a Delete is refused for (owner, 2026-12-19).
  def self.users(services, mount)
    services.to_h.flat_map do |role, inputs|
      inputs.to_h.filter_map { |input, value| [ role, input ] if value.to_s == mount || value.to_s.start_with?("#{mount}/") }
    end
  end

  def self.users_sentence(users, mount) = "#{users.map { |role, input| "#{role}'s #{input}" }.to_sentence} #{users.one? ? 'is' : 'are'} on #{mount}"

  # Where it mounts on the instance it is attached to (ADR 0017).
  def mount = "/srv/#{name}"

  # The size shown: vSphere's when its VM reported it, else what state records.
  def size_gb = real_gb || recorded_gb || declared_gb

  # Terraform's state records a size vSphere doesn't have: a grow that failed on ESXi's lock (VOLUMES-SPIKE quirk 1).
  def stale? = real_gb.present? && recorded_gb.present? && real_gb != recorded_gb

  # As Generated::InstanceFile and Generated::VolumesFile take it, at its declared size.
  def file_values = { "name" => name, "size_gb" => declared_gb, "path" => path }

  def tenant_label = Tenants::Roots.label(tenant)
end
