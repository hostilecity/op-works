# Every disk of some instances, a row each (VOLUME-DISKS, FR-7.1, FR-2.3): their system disks, their volumes and the ones
# an open change adds or attaches, with use and fill dates from the daily size check (SizeSample), the services with data
# on each, and the change open on it. The Disks screen's rows, unattached volumes included, and an instance's Disks tab's
# (InstanceDisks). Read-only.
class DiskList
  # What both kinds of row show of the filesystem on them, nil before the first sample.
  module Measured
    # Expected to fill within the alert's window at its 90-day rate (AC-5.4).
    def filling? = filesystem&.full_at.present? && filesystem.full_at < Time.current + SizeSample::ALERT_WITHIN

    def percent = (filesystem.latest.bytes * 100.0 / filesystem.latest.capacity).round
  end

  # An instance's system disk: its size as vSphere reports it, mounted at /.
  SystemRow = Data.define(:instance, :filesystem) do
    include Measured

    def system? = true

    def mount = "/"
  end

  # A volume (ADR 0017): attached to instance, or unattached (instance nil, volume.volumes_file naming the retired
  # instance it was on), with its filesystem at /srv/<name>. state: nil, or "adding" or "attaching" while its change
  # (change) is open, before its apply; such a row has no volume yet, or the unattached one it takes. "growing" or
  # "deleting": the volume's own Grow or Delete is open. size_gb: the size shown, vSphere's when known. stale: Terraform's
  # state records another size (VOLUMES-SPIKE quirk 1).
  VolumeRow = Data.define(:name, :instance, :volume, :size_gb, :filesystem, :state, :change) do
    include Measured

    def system? = false

    def mount = "/srv/#{name}"

    def attached? = instance.present?

    def stale? = volume&.stale? || false
  end

  # unattached: with the volumes no instance has.
  def initialize(instances, unattached: false)
    @instances = instances
    @unattached = unattached
  end

  # By instance, its system disk first, then its volumes by name; the unattached ones last.
  def rows
    @rows ||= (@instances.map { SystemRow.new(instance: _1, filesystem: mounted(_1, "/")) } + volume_rows + pending_rows)
              .sort_by { |row| [ row.instance ? 0 : 1, row.instance&.name.to_s, row.instance&.tenant.to_s, row.system? ? "" : row.name ] }
  end

  # The services with data on a row's disk, by the catalog's names (VOLUME-ROLES).
  def data(row)
    return [] unless row.instance

    services = services_of[[ row.instance.tenant, row.instance.name ]]&.services
    return Volume.placements(services, catalog).filter_map { |volume, label| label if volume.nil? } if row.system?

    row.volume ? Volume.user_labels(Volume.users(services, row.mount, catalog), catalog) : []
  end

  # A Grow on an instance that was off left the volume's filesystem as it was (owner, 2026-12-21): said while the volume
  # is attached, the latest Grow's mark by the volume's path, which a tenant move or rename keeps.
  def ungrown?(row) = row.instance.present? && !row.system? && row.volume.present? && ungrown.include?(row.volume.path)

  private

  def volumes
    @volumes ||= begin
      found = Volume.current.order(:name, :path)
      (@unattached ? found : found.where(tenant: @instances.map(&:tenant), instance_name: @instances.map(&:name))).to_a
    end
  end

  def by_key = (@by_key ||= @instances.index_by { [ _1.tenant, _1.name ] })

  def sizes = (@sizes ||= SizeSample.disks_by_instance(tenants: @instances.map(&:tenant).uniq, names: @instances.map(&:name).uniq))

  # The filesystem sampled at mount with a capacity, or nil before the first sample.
  def mounted(instance, mount)
    sizes.fetch([ instance.tenant, instance.name ], []).find { _1.subject == mount && _1.latest.capacity.to_i.positive? }
  end

  def services_of
    @services_of ||= InstanceService.where(tenant: @instances.map(&:tenant).uniq, name: @instances.map(&:name).uniq).index_by { [ _1.tenant, _1.name ] }
  end

  def catalog
    return @catalog if defined?(@catalog)

    @catalog = Volume.recorded_catalog
  end

  def ungrown = (@ungrown ||= ChangeRequest.where(kind: "volume_grow", volume_path: volumes.map(&:path)).where.not(filesystem_ungrown_at: nil).pluck(:volume_path).to_set)

  def volume_rows
    changing = ChangeRequest.pending.where(kind: ChangeRequest::VOLUME_CHANGE_KINDS).order(:id).index_by { [ _1.root, _1.volume_path ] }
    volumes.reject { taken.include?([ _1.tenant, _1.path ]) }.filter_map do |volume|
      instance = volume.instance_name && by_key[[ volume.tenant, volume.instance_name ]]
      next unless instance || volume.volumes_file

      row = VolumeRow.new(name: volume.name, instance:, volume:, size_gb: volume.size_gb, filesystem: instance && mounted(instance, volume.mount), state: nil, change: nil)
      requested = requesting[[ volume.tenant, volume.path ]] if instance.nil?
      next row.with(state: "attaching", change: requested) if requested

      change = changing[[ volume.tenant, volume.path ]]
      change ? row.with(state: change.kind == "volume_grow" ? "growing" : "deleting", change:) : row
    end
  end

  # Unattached volumes an open request attaches to the instance it creates (VOLUME-DISKS part 4).
  def requesting
    @requesting ||= ChangeRequest.pending.where(kind: "request").where("jsonb_array_length(files) > 1").order(:id).each_with_object({}) do |change, found|
      Array(change.files.first.dig("write", "volumes")).each { found[[ change.root, _1["path"] ]] = change }
    end
  end

  def pending_rows = pending.first

  def taken = pending.last

  # Rows for the volumes open changes add or attach, and the unattached volumes those attaches take ([tenant, path]): a
  # change's new volume is one its instance file has that its instance doesn't yet.
  def pending
    @pending ||= begin
      rows, taken = [], []
      attached = volumes.select(&:instance_name).group_by { [ _1.tenant, _1.instance_name ] }
      ChangeRequest.pending.where(kind: ChangeRequest::VOLUME_KINDS).order(:id).each do |change|
        instance = by_key[[ change.root, change.instance_name ]] or next
        have = attached.fetch([ change.root, instance.name ], []).map(&:path)
        Array(change.files.first.dig("write", "volumes")).reject { have.include?(_1["path"]) }.each do |added|
          taken << [ change.root, added["path"] ] if change.kind == "volume_attach"
          rows << VolumeRow.new(name: added["name"], instance:, volume: nil, size_gb: added["size_gb"], filesystem: nil, state: change.kind == "volume_attach" ? "attaching" : "adding", change:)
        end
      end
      [ rows, taken ]
    end
  end
end
