module Runs
  # Records the volumes a tenant root's plan found (VOLUME-DISKS part 2, ADR 0017): each vsphere_virtual_disk in git or
  # state, with its size in git, in state and in vSphere (TerraformPlan#volumes), the instance whose file attaches it,
  # and, read from main's checkout, the volumes_<instance>.tf that declares it when no instance does. A volume no longer
  # in git or state is marked removed, not deleted. A plan rarely has vSphere's size, which the plan's run reads next
  # (Runs::PlanJob#read_volume_sizes): without one, the last size read stays, in case that reading fails (known_gb).
  class VolumeSync
    # A volumes file's disk paths, as Generated::VolumesFile writes them.
    PATH_LINE = /^\s*vmdk_path\s*=\s*"(?<path>volumes\/[a-z0-9-]+\/[a-z0-9-]+\.vmdk)"\s*$/

    def initialize(run:, tenant:, plan:, now:, repo:)
      @run = run
      @tenant = tenant
      @plan = plan
      @now = now
      @repo = repo
    end

    def call
      files = volumes_files
      # A merged rename whose records aren't changed yet: a volume stays with the name its instance's row has (InstanceSync).
      @renaming = ChangeRequest.renaming(@tenant).to_h(&:reverse)
      seen = @plan.volumes.select { _1.declared_gb || _1.recorded_gb }
      unsettled = ChangeRequest.renames_unsettled(@tenant, seen: seen.flat_map { [ _1.declared_by, _1.instance ] }.compact, since: @run.started_at)
      Volume.transaction do
        seen.each { |found| record(found, files) unless ([ found.declared_by, found.instance ] & unsettled).any? }
        Volume.current.where(tenant: @tenant).where.not(address: seen.map(&:address)).update_all(removed_at: @now, updated_at: @now)
      end
      seen.size
    end

    private

    def record(found, files)
      volume = Volume.find_or_initialize_by(tenant: @tenant, address: found.address)
      name = File.basename(found.path, ".vmdk")
      volume.update!(path: found.path, name:, declared_gb: found.declared_gb, recorded_gb: found.recorded_gb, real_gb: found.real_gb || known_gb(volume, found),
                     instance_name: known_as(found.declared_by), attached_to: known_as(found.instance), unit_number: found.unit_number,
                     volumes_file: (files[found.path] unless found.declared_by), last_plan_run: @run, observed_at: @now, removed_at: nil,
                     **{ create_directories: found.create_directories }.compact)
    end

    # The last size read, while it is still of this file where it was: not once it is on another instance, nor for a
    # volume that was gone. Nor once state records another size: a Grow since then would look like one that failed.
    def known_gb(volume, found)
      volume.real_gb if volume.removed_at.nil? && volume.path == found.path && volume.recorded_gb == found.recorded_gb && [ nil, volume.attached_to ].include?(known_as(found.instance))
    end

    def known_as(name) = @renaming.fetch(name, name)

    # disk path => the instance a volumes_<instance>.tf on main is named for, from files in the console's form.
    def volumes_files
      folder = @repo.join(Tenants::Roots.path(@tenant))
      folder.glob("volumes_*.tf").sort.each_with_object({}) do |file, found|
        name = Generated::VolumesFile::FILE.match(file.basename.to_s)&.[](:name)
        next unless name && file.file? && !file.symlink?

        text = file.read
        next unless Generated::Header.state(text) == :intact

        text.scan(PATH_LINE).flatten.each { found[_1] = name }
      end
    end
  end
end
