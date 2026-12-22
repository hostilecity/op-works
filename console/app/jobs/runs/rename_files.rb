module Runs
  # What the propose run does for a rename (INSTANCE-RENAME) before anything is pushed: makes each services file from
  # main's own, checks that nothing on main would still name the instance by its old name, and that Cloudflare has no
  # record of its new DNS name. The console's records say which files name it, but only main is right.
  module RenameFiles
    include CloudflareRecords

    private

    # Someone merged its pull request on GitHub, at the approved commit or another: main has the rename, so main is planned.
    def adopt_rename!(change, log)
      return unless change.kind == "rename" && !change.merged? && change.pr_number

      merge = github.merge_of(change.pr_number, branch: change.branch) or return
      change.merged!(merge)
      log.console("Pull request ##{change.pr_number} was merged on GitHub, as #{merge[0, 7]}.")
    end

    def prepare_rename!(change, workspace, log)
      return unless change.kind == "rename"

      repo = workspace.join("repo")
      refuse_unlisted!(change, repo)
      refuse_taken_dns_name!(change, log)
      catalog = ServiceCatalog.new(repo)
      files = change.files.map { |file| file.key?("services") ? { "services" => file["services"].merge("content" => renamed_services(change, repo, catalog, file["services"])) } : file }
      change.update!(files:) unless files == change.files
    end

    # One services file as main has it: every route to the instance under its new name, and in its own, the folder its
    # backups stay in (ADR 0018), which is the first name it had. Going back to that name needs no folder.
    def renamed_services(change, repo, catalog, file)
      tenant = file["tenant"] || change.root
      path = Generated::ServicesFile.path_for(tenant, file["from"])
      services = Generated::ServicesFile.read(main_text(repo, path), catalog:).deep_dup
      Array(services.dig(ServiceCatalog::TUNNEL, "routes")).each { _1["vm"] = change.instance_name if _1["vm"] == change.renamed_from }
      if tenant == change.root && file["from"] == change.renamed_from && (backups = services[ServicesRequest::BACKUP_ROLE])
        folder = backups["folder"] || change.renamed_from
        folder == change.instance_name ? backups.delete("folder") : backups["folder"] = folder
      end
      Generated::ServicesFile.new(tenant:, name: file["name"], services:, catalog:).content
    rescue ServiceCatalog::Invalid => e
      raise Runs::Failure.new("refused", "#{path} on main can't be written again (#{e.message}): nothing was pushed")
    end

    def main_text(repo, path)
      file = repo.join(path)
      text = file.file? && !file.symlink? ? file.read : nil
      raise Runs::Failure.new("refused", "#{path} isn't on main as the console wrote it: nothing was pushed") unless Generated::Header.state(text) == :intact

      text
    end

    # Main holds a tunnel's route or an access rule that names the instance, in a file the change doesn't write: the
    # console hasn't seen it yet. Left behind, the route would lead nowhere and the rule would stop matching.
    def refuse_unlisted!(change, repo)
      found = naming_files(change, repo) - change.paths
      return if found.empty?

      raise Runs::Failure.new("refused", "#{found.first(3).to_sentence} on main #{found.one? ? 'names' : 'name'} #{change.renamed_from}, which the console hasn't seen yet: refresh, then rename it again. Nothing was changed")
    end

    # Every file on main, in any root, that names the instance: a route to it, a rule on it or from it, or an access file
    # of the older kind. When only the DNS name changes, a route's file says nothing new, so it needn't be in the change.
    def naming_files(change, repo)
      old = Regexp.escape(change.renamed_from)
      routes = change.name_changes? ? repo.glob("tf-config/{projects,tenants}/*/instance_*.services.yml").select { |file| file.file? && file.read.match?(/^\s+(?:- )?vm: "?#{old}"?$/) } : []
      rules = repo.glob("tf-config/projects/network/access_*.tf").select do |file|
        file.file? && (file.basename.to_s == "access_#{change.renamed_from}.tf" || file.read.match?(/^\s+"#{old}"\s+= \{|\b(?:vm|source) = "#{old}"/))
      end
      (routes + rules).map { _1.relative_path_from(repo).to_s }.sort
    end

    # The new DNS name has a record in the zone, made by hand or for something else.
    def refuse_taken_dns_name!(change, log, nothing: "nothing was pushed")
      return unless change.dns_changes?

      raise Runs::Failure.new("refused", "#{change.dns_to} already has a DNS record in Cloudflare: choose another DNS name, or remove it there first. #{nothing.upcase_first}") if recorded_names(change.dns_to.split(".", 2).last, [ change.dns_to ], nothing:).any?

      log.console("No DNS record in Cloudflare for #{change.dns_to}.")
    end

    # Files whose moved block names a module this change declares again in the same root (Generated::Moved): Terraform
    # refuses the two together, so they are written again without it. Any kind of change that uses a renamed instance's old
    # name: a request, a move, another rename, a tunnel.
    def drop_moved_blocks!(change, repo, log)
      writes = change.file_operations.select { _1.first == :write }.map(&:last)
      found = writes.group_by { File.dirname(_1.path) }.flat_map do |folder, files|
        modules = files.flat_map(&:declarations).select { _1.first == "module" }.map(&:last)
        next [] if modules.empty?

        repo.join(folder).glob("*.tf").sort.reject { _1.symlink? || change.paths.include?("#{folder}/#{_1.basename}") }.filter_map { Generated::Moved.dropped("#{folder}/#{_1.basename}", _1.read, modules) }
      end
      return if found.empty?

      change.update!(unmoved_files: found.map { { "path" => _1.path, "content" => _1.content } })
      log.console("#{found.map(&:path).to_sentence} #{found.one? ? 'leaves' : 'leave'} out the block of a rename that is done, so its old name can be used again.")
    end
  end
end
