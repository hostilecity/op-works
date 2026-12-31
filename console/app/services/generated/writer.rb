module Generated
  # Writes and deletes generated files in a checkout of the repository (P2-GENERATED, FR-2.4, ADR 0004). The only paths
  # it touches are <root>/instance_<name>.tf, its .services.yml (ServicesFile, P4-INSTALL) and its .tunnel.tf
  # (TunnelFile, CLOUDFLARE-TUNNEL-SERVICE), and a move's
  # import_<name>.tf and removed_<name>.tf (MoveFiles, TENANT-MOVE), and a new tenant's access_control_<name>.tf
  # (AccessControlFile, CLOUDFLARE-ACCESS-SERVICE), and a retired instance's volumes_<name>.tf (VolumesFile,
  # VOLUME-DISKS), in a current tenant's root
  # whose root is written (Tenants::Roots: tf-config/tenants/<name> or a legacy tenant's tf-config/projects/<name>),
  # tf-config/projects/network/access_<name>.tf (AccessFile, ADR 0016) and access_tenant_<name>.tf (TenantAccessFile,
  # ACCESS-PORTS), the tenants file (TenantsFile), an instance's deploy key (InstanceKeyFile) and those taken off it (OldKeysFile), a tenant's from before those (DeployKeyFile, SSH-KEYS), whose folder it makes too, the keys on every instance (PersonalKeysFile), and a current new tenant's four root files, backend.tf, providers.tf,
  # variables.tf and .terraform.lock.hcl in tf-config/tenants/<name>/ (TenantRoot, TENANT-CREATE), whose folder it makes when it isn't there.
  # Never through a symlink;
  # it overwrites or deletes a file only when the file's checksum still matches, and refuses with the difference
  # otherwise. Used by the worker when it prepares a pull request (P2-REQUEST, P2-RESIZE).
  #
  # One exception (LEGACY-TENANT-DELETE, ADR 0023 point 3, amending ADR 0004, owner, 2026-12-13): delete_root removes an
  # emptied legacy tenant's whole folder, tf-config/projects/<name>/, hand-written files included, for its tenant_root
  # change alone, and only while LegacyTenantDeletion's checks pass again under the request lock. It removes the folder
  # whole, file by file, and never edits one; any other kind deleting a hand-written file is still refused.
  class Writer
    PATH = %r{\A(?<root>tf-config/(?:projects|tenants)/[a-z][a-z0-9-]{0,23})/instance_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.tf\z}
    CONTEXT = 3 # lines around each change in a diff

    # tenant: its tenant's key; the file goes in that tenant's root, whatever its kind.
    def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/instance_#{name}.tf"

    # root: the checkout's top directory.
    def initialize(root)
      @root = File.realpath(root)
    end

    # Writes file (an InstanceFile). Returns :created, :updated or :unchanged; raises Refused.
    # leaving: the paths the same change writes or deletes after this file, whose declarations it takes over (an
    # Attach's volume, out of its volumes file): no conflict with them.
    def write(file, leaving: [])
      path = file.path
      absolute, folder = checked(path, make: true)
      existing = read(absolute)
      content = file.content
      if file.respond_to?(:writable?) && !file.writable?
        raise Refused.new(:no_record_id, path, "#{path} has no record ID: the move's propose run reads it from the source's state.") if file.unwritable_reason == :no_record_id
        if file.unwritable_reason == :no_zone
          raise Refused.new(:no_zone, path, "#{path} names no DNS zone: it is a change from before VM-DNS-ZONE. Run bin/rails tenants:convert_dns_zone, or request it again.")
        end
        raise Refused.new(:no_disk_label, path, "#{path} names no disk label: it is a change from before VM-ONE-SHAPE. Run bin/rails vms:convert_one_shape, or request it again.")
      end
      return :unchanged if existing == content

      refuse_unless_ours(path, existing, content, replaces: (file.replaces if file.is_a?(InstanceKeyFile)))
      refuse_conflicts(file, absolute, leaving.map { File.join(@root, _1.to_s) })
      atomic_write(absolute, content) { still(path, absolute, folder, existing, content) }
      existing.nil? ? :created : :updated
    end

    # Deletes the generated file at path (retiring an instance). Returns :deleted or :absent; raises Refused.
    def delete(path)
      path = path.to_s
      raise Refused.new(:outside, path, "The console never deletes #{path}.") if path == TenantsFile::PATH # review R106-10
      absolute, folder = checked(path)
      existing = read(absolute)
      return :absent if existing.nil?

      refuse_unless_ours(path, existing, nil)
      still(path, absolute, folder, existing, nil)
      File.delete(absolute)
      :deleted
    end

    # Deletes a legacy tenant's root folder whole for change, its tenant_root change: every file in it, then the folder.
    # Refused, deleting nothing, for any other path or kind, a folder holding anything but regular files (a link, a
    # subfolder), or one still declaring, importing or forgetting a VM. Returns the paths it deleted.
    def delete_root(path, change:)
      path = path.to_s
      key = Tenants::Roots.key_at(path)
      unless change.kind == "tenant_root" && key && Tenants::Roots.legacy?(key) && change.root == key && change.paths == [ path ]
        raise Refused.new(:outside, path, "The console deletes a whole root folder only for an emptied legacy tenant, in its own tenant_root change: not #{path.inspect}.")
      end
      refuse_root_deletion(path, key, change)

      absolute, folder = checked_folder(path)
      names = Dir.children(absolute).sort
      names.each do |name|
        file = File.join(absolute, name)
        raise Refused.new(:outside, path, "#{path}/#{name} isn't a regular file: the console removes a root folder only as plain files, never through a link.") if File.symlink?(file) || !File.file?(file)
        raise Refused.new(:not_empty, path, "#{path}/#{name} is still on main: retire or move its instance, and tidy its move, first.") if LegacyTenantDeletion::VM_FILES.match?(name)
      end
      raise Refused.new(:outside, path, "#{path} changed while the console was deleting it.") unless identity(absolute) == folder && Dir.children(absolute).sort == names

      names.each { File.delete(File.join(absolute, _1)) }
      Dir.rmdir(absolute)
      names.map { "#{path}/#{_1}" }
    end

    private

    # The tenant is current and legacy, and its deletion's checks pass again, under the request lock, so nothing new on
    # its root starts in between.
    def refuse_root_deletion(path, key, change)
      reason = ChangeRequest.transaction do
        RequestLock.take
        tenant = Tenant.current.find_by(key:, legacy: true)
        tenant ? LegacyTenantDeletion.new(tenant:, change:).refusal : "#{Tenants::Roots.label(key)} isn't a current legacy tenant."
      end
      raise Refused.new(:refused, path, "#{path} can't be deleted now: #{reason.downcase_first}") if reason
    end

    # A root folder in the checkout, every step a real directory, and its identity.
    def checked_folder(path)
      parts = path.split("/")
      parts.each_index do |i|
        step = File.join(@root, *parts[0..i])
        next if File.directory?(step) && !File.symlink?(step)

        raise Refused.new(:outside, path, "#{parts[0..i].join('/')} is not a folder in the repository.")
      end
      absolute = File.join(@root, path)
      [ absolute, identity(absolute) ]
    end

    # The absolute path for a relative one the console may write, and its folder's identity, or Refused. Every directory
    # on the way must be a real directory inside the checkout, and the file itself, if present, a regular file.
    # make: a write, which may make a new tenant's root folder; a delete never makes one.
    def checked(path, make: false)
      path = path.to_s # a Pathname too (review R87-6)
      match = PATH.match(path) || ServicesFile::PATH.match(path) || TunnelFile::PATH.match(path) || MoveFiles::ImportFile::PATH.match(path) || MoveFiles::RemovedFile::PATH.match(path) ||
              AccessControlFile::PATH.match(path) || VolumesFile::PATH.match(path) || InstanceKeyFile::PATH.match(path) || OldKeysFile::PATH.match(path)
      root_file = TenantRoot::PATH.match(path)
      key_file = DeployKeyFile::PATH.match(path)
      unless path == TenantsFile::PATH || path == PersonalKeysFile::PATH || path == RemovedKeysFile::PATH || AccessFile::PATH.match?(path) || TenantAccessFile::PATH.match?(path) || (key_file && Tenant.networked.exists?(key: key_file[:tenant])) || (match && Tenants::Roots.vm.include?(Tenants::Roots.key_at(match[:root]))) ||
             (VolumesFile::PATH.match?(path) && Tenants::Roots.deleting.include?(Tenants::Roots.key_at(match[:root]))) ||
             (root_file && Tenant.current.networked.exists?(key: root_file[:name]))
        raise Refused.new(:outside, path, "The console writes only instance_<name>.tf, instance_<name>.services.yml, instance_<name>.tunnel.tf, instance_<name>.deploy.pub, instance_<name>.deploy.old, a move's import_<name>.tf and removed_<name>.tf, " \
                                          "access_control_<name>.tf and volumes_<name>.tf files in a tenant's root, access_<name>.tf and access_tenant_<name>.tf in the network project's, " \
                                          "#{TenantsFile::PATH}, a new tenant's deploy key in #{DeployKeyFile::FOLDER}, #{PersonalKeysFile::PATH}, #{RemovedKeysFile::PATH} and a new tenant's root files (#{TenantRoot::FILES.join(', ')}), not #{path.inspect}.")
      end
      make_folder(root_file[:root]) if root_file && make
      make_folder(DeployKeyFile::FOLDER) if key_file && make

      absolute = File.join(@root, path)
      directory = File.dirname(absolute)
      parts = path.split("/")[0...-1]
      parts.each_index do |i|
        step = File.join(@root, *parts[0..i])
        next if File.directory?(step) && !File.symlink?(step)

        raise Refused.new(:outside, path, "#{parts[0..i].join('/')} is not a folder in the repository.")
      end
      raise Refused.new(:outside, path, "#{path} is outside the repository.") unless File.realpath(directory).start_with?("#{@root}/")
      if File.symlink?(absolute) || (File.exist?(absolute) && !File.file?(absolute))
        raise Refused.new(:outside, path, "#{path} is not a regular file.")
      end

      [ absolute, identity(directory) ]
    end

    # A new tenant's root folder, tf-config/tenants/<name>, or the deploy keys', and the folder it is in, each made when it isn't there:
    # one level at a time, inside a real tf-config folder, never through a link (checked again just after).
    def make_folder(folder)
      parent = File.join(@root, "tf-config")
      folder.split("/").drop(1).each do |part|
        break unless File.directory?(parent) && !File.symlink?(parent)

        step = File.join(parent, part)
        Dir.mkdir(step, 0o755) unless File.exist?(step) || File.symlink?(step)
        parent = step
      end
    end

    def identity(directory) = File.lstat(directory).then { [ _1.dev, _1.ino, File.realpath(directory) ] }

    # Right before the rename or delete: the folder is the one checked (not swapped for a link since), and the file still
    # holds what was read, so a hand edit in between is refused too (review R87-3). The checkout belongs to the worker;
    # this narrows the window rather than closing it.
    def still(path, absolute, folder, existing, content)
      directory = File.dirname(absolute)
      unless !File.symlink?(directory) && identity(directory) == folder
        raise Refused.new(:outside, path, "#{File.dirname(path)} changed while the console was writing.")
      end
      return if read(absolute) == existing

      refuse_unless_ours(path, read(absolute), content)
      raise Refused.new(:edited, path, "#{path} changed while the console was writing it.", diff: diff(path, content, read(absolute)))
    end

    # Another file of the root already declaring this module or output: Terraform would refuse the plan, after the pull
    # request is open (review R87-1).
    def refuse_conflicts(file, absolute, leaving = [])
      return if file.declarations.empty?

      # A resource's name is its type and its name, two labels (InstanceFile's volumes): any space between them.
      declares = /^\s*(?:#{file.declarations.map { |kind, name| "#{kind}\\s+\"#{name.split('" "').map { Regexp.escape(_1) }.join('"\\s+"')}\"" }.join('|')})\s*\{/
      Dir.glob(File.join(File.dirname(absolute), "*.tf")).sort.each do |other|
        next if other == absolute || leaving.include?(other) || File.symlink?(other) || !File.file?(other)
        next unless File.binread(other).force_encoding(Encoding::UTF_8).scrub.match?(declares)

        raise Refused.new(:conflict, file.path, "A name this file declares for #{file.name} is already declared in #{File.join(File.dirname(file.path), File.basename(other))}: pick another name.")
      end
    end

    def read(absolute) = File.file?(absolute) ? File.binread(absolute).force_encoding(Encoding::UTF_8) : nil

    # An instance's deploy key has no header: a file that is one public key can go, or be written as it is, but another key takes
    # its place only for a change that names it (replaces: its fingerprint).
    def refuse_unless_ours(path, existing, content, replaces: nil)
      if InstanceKeyFile::PATH.match?(path)
        key = InstanceKeyFile.key(existing)
        return if existing.nil? || (key && (content.nil? || key == InstanceKeyFile.key(content) || Integrations::InstanceAccess.fingerprint(key) == replaces))

        raise Refused.new(:edited, path, "#{path} #{key ? 'has another key than the one that was approved' : "isn't one public key"}, so the console won't change it.")
      end
      case Header.state(existing)
      when :not_generated
        raise Refused.new(:not_generated, path, "#{path} wasn't generated by the console, so it won't change it. Convert it in a pull request first.",
                          diff: diff(path, content, existing))
      when :edited
        raise Refused.new(:edited, path, "#{path} was edited by hand since the console wrote it, so it won't overwrite it.", diff: diff(path, content, existing))
      end
    end

    # A unified diff from what the console would write (or nothing, for a delete) to what is there.
    def diff(path, ours, theirs)
      return "#{path} is empty." if theirs.to_s.empty? # nothing to show line by line (review R87-5)

      lines = []
      Diff::LCS.sdiff(ours.to_s.lines, theirs.to_s.lines).each do |change|
        lines << [ " ", change.old_element ] if change.action == "="
        lines << [ "-", change.old_element ] if %w[- !].include?(change.action)
        lines << [ "+", change.new_element ] if %w[+ !].include?(change.action)
      end
      out = +"--- #{path} (as the console would write it)\n+++ #{path} (as it is)\n"
      hunks(lines).each do |first, last|
        old_start, new_start = lines[0...first].then { |before| [ before.count { _1[0] != "+" }, before.count { _1[0] != "-" } ] }
        slice = lines[first..last]
        old_count, new_count = slice.count { _1[0] != "+" }, slice.count { _1[0] != "-" }
        out << "@@ -#{old_start + (old_count.zero? ? 0 : 1)},#{old_count} +#{new_start + (new_count.zero? ? 0 : 1)},#{new_count} @@\n"
        slice.each { |mark, text| out << mark << text << (text.end_with?("\n") ? "" : "\n\\ No newline at end of file\n") }
      end
      out
    end

    # [first, last] index ranges of changed lines with CONTEXT lines around them, merged where they touch.
    def hunks(lines)
      changed = lines.each_index.reject { lines[_1][0] == " " }
      changed.each_with_object([]) do |index, ranges|
        first, last = [ index - CONTEXT, 0 ].max, [ index + CONTEXT, lines.size - 1 ].min
        if ranges.any? && first <= ranges.last[1] + 1
          ranges.last[1] = last
        else
          ranges << [ first, last ]
        end
      end
    end

    # In the same folder, then renamed over the file: never a half-written file, and a rename replaces a link rather
    # than following it. Mode 0644 whatever the umask, and on disk before the rename (review R87-8). The block runs just before the rename.
    def atomic_write(absolute, content)
      temporary = "#{absolute}.#{SecureRandom.hex(6)}.tmp"
      File.open(temporary, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |out|
        out.write(content)
        out.chmod(0o644)
        out.fsync
      end
      yield
      File.rename(temporary, absolute)
    ensure
      File.delete(temporary) if temporary && File.exist?(temporary)
    end
  end
end
