module Runs
  # A new volume's folder on the datastore, volumes/<instance> (VOLUME-DISKS, 2026-12-23). hashicorp/vsphere 2.12.0 can make
  # it with a disk file (create_directories = true), but fails when it is there already, as it is for an instance's second
  # volume, for one added after another was deleted, and for a retired instance's name used again. So a new volume's file
  # says false, and the worker makes the folder over the vSphere API just before the apply, one that is there being fine.
  #
  # A file from before that says true, for good: a change of it would replace the disk. One whose disk isn't made yet, of a
  # change opened before that, still works alone in a folder that isn't there; any other is refused before it is merged, or
  # before anything is applied.
  module VolumeFolders
    private

    # files: { path => whether Terraform makes its folder } (TerraformPlan#new_volume_files).
    def make_volume_folders!(change, files, log)
      folders = files.reject { |_, terraform| terraform }.keys.map { File.dirname(_1) }.uniq
      return if folders.empty?

      change.touched!
      guest = volume_guest
      folders.each { |folder| log.console(guest.make_folder(folder) ? "Made the folder #{folder} on the datastore." : "The folder #{folder} is on the datastore already.") }
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "couldn't make the folder for #{files.keys.to_sentence} on the datastore (#{masked(e.message).first(200)}): nothing was applied. " \
                                       "The vSphere account needs Datastore > Low level file operations")
    end

    # Before the merge, from the change's own files. When vSphere can't be asked, the change waits for approval again.
    def refuse_stuck_request!(change)
      stuck = stuck_volumes(change.new_volumes.to_h { [ _1["path"], _1["create_directories"] != false ] }) do |why|
        return refuse_unmerged!(change, "#{why}: nothing was merged. Approve it again once vSphere answers")
      end
      refuse_unmerged!(change, "#{stuck_words(stuck)} Reject this change, then ask for it again. Nothing was merged") if stuck.any?
    end

    def refuse_stuck_volumes!(change, files)
      stuck = stuck_volumes(files)
      return if stuck.empty?

      way = change.merged? ? change.undo_add_words || "Nothing on main can be applied until its pull request is reverted on GitHub." : "Reject this change, then ask for it again."
      raise Runs::Failure.new("refused", "#{stuck_words(stuck)} #{way} Nothing was applied")
    end

    # Of those whose folder Terraform would make, each whose folder is there already, or will be for another one of these.
    # The block, when there is one, is given why vSphere couldn't be asked.
    def stuck_volumes(files)
      guest = volume_guest if files.value?(true)
      files.select { |path, terraform| terraform && (files.keys.count { File.dirname(_1) == File.dirname(path) } > 1 || guest.folder?(File.dirname(path))) }.keys
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      why = "couldn't look for a volume's folder on the datastore (#{masked(e.message).first(200)})"
      yield why if block_given?
      raise Runs::Failure.new("error", "#{why}: nothing was changed")
    end

    def stuck_words(paths) = "#{paths.map { File.basename(_1, '.vmdk') }.to_sentence} can't be made: this was written before the console could add a volume to a folder that is there."
  end
end
