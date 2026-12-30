module Runs
  # The weekly image (P3-BUILD, FR-3.1, ADR 0005): packer build of images/, or of a family's folder there, at main's
  # current commit, for one image family (ADR 0020), from its latest point release. It records
  # what was built on an Image. The weekly families build one at a time: the queue holds the next one's until this one ends
  # (limits_concurrency), whatever the runs queue's threads.
  #
  # - **A family that is off** builds only when somebody asks (Images, Build now), and gives way to the weekly ones: it waits
  #   while one of theirs runs, and theirs never waits for it. It has a queue key of its own, starts only with room left for
  #   theirs too, and cleans up only its own family's old images. What it needs is checked before anything is made (ready!).
  #
  # - **The ISO** (Runs::ImageSource). Its SHA-256 is read from the OS's SHA256SUMS over HTTPS before the build (Ubuntu's
  #   list is signed, and its signature is checked against the key in images/keys) and handed to Packer, which checks the
  #   downloaded ISO against it before uploading it. A mismatch stops the build before anything is installed.
  # - **vSphere.** The password goes in Packer's environment only. The host's certificate is checked against the
  #   integration's pin, or the system's CAs, never skipped (insecure_connection = false).
  # - **Preseed.** The build VM fetches it over HTTP from the preseed server, a Kamal accessory on the console host, at
  #   IMAGE_BUILD_HTTP (a private LAN address and port). The worker publishes no port: it writes the preseed onto the
  #   accessory's volume under a random name for this build alone, and removes it when the build ends (review R93-1).
  #   Ubuntu's installer reads a folder, with its autoinstall in user-data.
  #   The preseed holds only a SHA-512 crypt hash of the build user's password, which is new for each build, masked in
  #   the log, and never stored (R93-3).
  # - **Network.** The build VM and the test boot's are on the legacy protected port group, or the one IMAGE_BUILD_NETWORK
  #   names: a tenant of their own (docs/runbooks/image-tenant.md). A named one is checked before each build, from a
  #   throwaway VM made from an image there is already: a build that can't reach its preseed or its OS's mirror would
  #   otherwise only stop when Packer has waited half an hour for it.
  # - **Output.** The OVA lands on the worker's volume (storage/images/<version>/), and its SHA-256 is checked again
  #   after packing. A failed build removes its partial output, and Packer removes the build VM (-on-error=cleanup).
  #   A worker killed mid-build leaves both: the run's recovery fails its Image, and sweep! removes partial output when
  #   the worker starts (R93-4), never an OVA it can't tell is partial; the README says how to find a build VM left on the host.
  # - **Gates** (P3-GATES, FR-3.2, ADR 0014). The OVA is then test-booted on a throwaway VM, test-<version>, created with
  #   Terraform from tf-config/test-boot in this run's workspace, with local state, and destroyed whatever the result.
  #   It must boot, finish cloud-init, grow its root filesystem to the test disk, and download and verify the latest
  #   agent release Fleet Security serves (Integrations::FleetReleases, read when the build starts; owner, 2026-12-17)
  #   without enrolling (when the releases can't be read, the agent check is skipped, SKIPPED, and said so in the log); it reports through guestinfo, read over the vSphere API. Only an image that
  #   passes every gate is built; one that fails is failed with the gate named, and Alerts::CheckJob raises an alert.
  # - **The baseline gate** (UBI-GATES, ADR 0020 section 6). The test VM is also compared with its family's baseline,
  #   images/baselines/<family>.yml, by images/check-baseline.py: only for a family that has it on (baseline_gate). The
  #   test VM of any other is given nothing of it.
  class ImageBuildJob < RunJob
    include TerraformWork

    job_type "image_build"
    parameter :image, :choice, in: -> { ImageFamilies.buildable_keys }

    PACKER_TIMEOUT = 3.hours
    # Solid Queue holds this from the moment a build is queued, so it covers time waiting in the queue too. Should one
    # outlast it, perform still waits for the running build rather than failing (BUSY_RETRY).
    limits_concurrency to: 1, key: ->(run_id) { self.class.weekly?(run_id) ? "image_build" : "image_build:#{Run.find(run_id).parameters['image']}" }, duration: 12.hours
    BUSY_RETRY = 5.minutes

    # cloudflare: the test boot's Terraform configures its provider (modules/vm), though the test VM gets no record.
    NEEDED = %w[github_app vsphere cloudflare].freeze
    IMAGES = -> { Rails.root.join("storage/images") }
    PACKER_PLUGINS = -> { Rails.root.join("storage/packer-plugins") }
    PACKER_CACHE = -> { Rails.root.join("storage/packer-cache") }
    PRESEEDS = -> { Rails.root.join("preseed") } # the preseed server's volume (config/deploy.yml)
    PRESEED = /\A\h{32}(\.cfg)?\z/ # a build's there: Debian's file, or Ubuntu's folder
    HASH_CHUNK = 64.megabytes
    HTTP = /\A(?<ip>(?:\d{1,3}\.){3}\d{1,3}):(?<port>\d{4,5})\z/
    NETWORK = /\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,79}\z/ # a port group's name in ESXi
    PRIVATE = [ IPAddr.new("10.0.0.0/8"), IPAddr.new("172.16.0.0/12"), IPAddr.new("192.168.0.0/16") ].freeze
    # Packer's own line for the ISO check (from its download step), and the step that starts after the OS is installed:
    # a mismatch counts only when no provisioning ran, so a guest's output can't pass for one (review R93-5).
    CHECKSUM_MISMATCH = "^==> [a-z0-9.-]+: .*checksums? (did not|didn't) match"
    PROVISIONED = "^==> [a-z0-9.-]+: (Provisioning with|Uploading)"
    # Its words when the build VM's tools never told the host an address (ip_wait_timeout).
    NO_ADDRESS_YET = "timeout waiting for IP address".freeze
    # The test boot (P3-GATES): its disk is bigger than any image's (Debian's has 10 GB, Ubuntu's 15), so the root
    # filesystem must grow.
    TEST_ROOT = "repo/tf-config/test-boot".freeze
    TEST_DISK_GB = 20
    TEST_TIMEOUT = 20.minutes
    TEST_POLL = 15.seconds
    NO_ADDRESS = "it got no address within 5 minutes: it didn't boot, or DHCP gave it none".freeze
    # Read errors in a row the poll rides out (a busy host after the import), before it gives up on the VM (R108-4).
    TEST_READ_FAILURES = 5
    # The agent gate's result when the build had no release to verify (Fleet Security's releases couldn't be read).
    SKIPPED = "skipped".freeze
    GATES = { "boots" => "Boots", "cloud_init" => "cloud-init completes", "disk" => "Disk grows", "agent" => "Agent release verifies",
              "baseline" => "Baseline", "cleanup" => "Test instance removed" }.freeze

    # Whether the run builds one of the families that Sunday's schedule does.
    def self.weekly?(run_id) = ImageFamilies.enabled_keys.include?(Run.find(run_id).parameters["image"])

    # A family's build that reaches a thread while another build runs stays queued and is tried again, as during a deploy.
    def perform(run_id)
      return retry_job(wait: BUSY_RETRY) if busy?(run_id)

      super
    end

    def secrets_for(_run)
      open_integrations!
      @build_password = SecureRandom.alphanumeric(32)
      github_secrets.merge("vsphere_password" => @credentials["vsphere"], "build_password" => @build_password, "cloudflare_api_token" => @credentials["cloudflare"])
    end

    def execute(run, log)
      raise Runs::Failure.new("refused", "another image build is running: one at a time") if busy?(run.id)

      family = ImageFamilies.fetch(run.parameters.fetch("image"))
      source = Runs::ImageSource.for(family)
      http = preseed_address
      @network = image_network
      enough_space!(family)
      ready!(run, family, source, log) unless family.enabled?
      named = nil
      image = Image.create!(version: Image.next_version(family.key, on_disk: IMAGES.().glob("*").map { _1.basename.to_s }), family: family.key, build_run: run)
      log.console("Building #{image.version}.")
      recording_failure(image) do
        agent_release!(image, log)
        in_workspace(run) do |workspace|
          commit = clone(log, workspace)
          named = images_named(workspace)
          image.update!(commit_sha: commit)
          run.update_columns(commit_sha: commit)
          dir = images_dir(workspace, family)
          iso = source.latest(beat: -> { @run.beat! }, repo: workspace.join("repo"), check: ->(argv, **options) { command(log).run(argv, allow_failure: true, **options) })
          image.update!(os_version: iso.version, iso_url: iso.url, iso_sha256: iso.sha256)
          log.console("#{source.os_name} #{iso.version}: #{iso.url}, SHA-256 #{iso.sha256} (from #{source.sums}).")
          prune_iso_cache(family, iso.version)
          check_network!(image, http, workspace, log) if @network
          with_preseed(dir, http, source) { packer(log, workspace, dir, image, source, iso, _1) }
          record!(image, dir, workspace)
          log.console("Packed #{image.version}: #{image.ova_path} (SHA-256 #{image.ova_sha256}), #{image.package_count} packages.")
          test_boot!(image, workspace, log)
          raise Runs::Ended unless @run.beat! # a run ended elsewhere meanwhile never makes a built image (R108-5)

          image.update!(state: "built", built_at: Time.current)
          log.console("Built #{image.version}: it passed every gate.")
        end
      end
      retire_unused(log, named, family) # after the build is recorded: a retirement error never fails it (R114-5)
    end

    # When the worker starts: removes what builds a stopped worker left on the volume, an image folder no built Image
    # owns and a preseed no running build serves (review R93-4). A build another worker is still running keeps its own.
    # A folder with an OVA stays, whatever the records say: after a restore from a backup (OPS-CONSOLE-RECOVERY) they may
    # not know an image instances are made from, and without its file no plan of their tenant works. Only an OVA cut off
    # as it was packed goes: its build failed, it has no checksum beside it, and nothing names it. Retiring an image
    # (retire_unused) is what deletes a finished one.
    def self.sweep!
      building = Image.where(state: "building").joins(:build_run).where(runs: { state: %w[queued running] }).pluck(:version)
      keep = Image.built.pluck(:version) + building
      removed = IMAGES.().glob("*").select(&:directory?).reject { keep.include?(_1.basename.to_s) || ova_to_keep?(_1) }.each { FileUtils.rm_rf(_1) }
      removed += PRESEEDS.().children.select { PRESEED.match?(_1.basename.to_s) }.each { FileUtils.rm_rf(_1) } if building.empty? && PRESEEDS.().directory?
      removed.size
    end

    def self.ova_to_keep?(folder)
      ovas = folder.glob("*.ova")
      cut_off = ->(ova) { !Pathname("#{ova}.sha256").size? && Image.failed.exists?(version: folder.basename.to_s) && Image.paths_in_use.exclude?(ova.to_s) }
      ovas.any? && !ovas.all?(&cut_off)
    end
    private_class_method :ova_to_keep?

    private

    def preseed_address
      match = HTTP.match(ENV["IMAGE_BUILD_HTTP"].to_s)
      ip = match && (IPAddr.new(match[:ip]) rescue nil)
      return match if ip && PRIVATE.any? { _1.include?(ip) } && (1024..65_535).cover?(match[:port].to_i)

      raise Runs::Failure.new("error", "IMAGE_BUILD_HTTP isn't set as <private LAN address>:<port>: the build VM can't fetch its preseed (console/README.md, Deploy)")
    end

    # The port group builds and test boots go on, or nil for the template's and the test boot's own default.
    def image_network
      name = ENV["IMAGE_BUILD_NETWORK"].presence or return
      return name if NETWORK.match?(name)

      raise Runs::Failure.new("error", "IMAGE_BUILD_NETWORK isn't a port group's name (console/README.md, Deploy)")
    end

    # Whether another build runs that this one waits for: any, for a family that is off; only the weekly families', for one
    # of them.
    def busy?(run_id)
      running = Run.where(job_type: "image_build", state: "running").where.not(id: run_id)
      self.class.weekly?(run_id) ? running.where("parameters ->> 'image' IN (?)", ImageFamilies.enabled_keys).exists? : running.exists?
    end

    # For a family that is off: that main has what its build reads, before an image is recorded or anything is downloaded.
    def ready!(run, family, source, log)
      in_workspace(run) do |workspace|
        clone(log, workspace)
        needs = [ family.template, *source.needs.map { Pathname(family.template).dirname.join(_1).to_s } ].map { "images/#{_1}" }
        missing = needs.reject { workspace.join("repo", _1).file? }
        raise Runs::Failure.new("error", "main has no #{missing.map { Pathname(_1).cleanpath.to_s }.to_sentence}, which a #{family.label} build needs. Merge it, then build again") if missing.any?
      end
    end

    # An ISO, the exported disk and the OVA packed from it (R93-7), by family. One that is off leaves the weekly families'
    # room too, since one of theirs may start meanwhile.
    def enough_space!(family)
      FileUtils.mkdir_p(self.class::IMAGES.())
      out, status = Open3.capture2("df", "-Pk", self.class::IMAGES.().to_s)
      free_kb = status.success? ? out.lines.last.to_s.split[3].to_i : 0
      free_gb = free_kb / 1024 / 1024
      needed = family.free_needed_gb + (family.enabled? ? 0 : ImageFamilies.enabled.map(&:free_needed_gb).max.to_i)
      return if free_gb >= needed

      also = ", with room for a weekly build beside it" if needed > family.free_needed_gb
      raise Runs::Failure.new("error", "the worker's volume has #{free_gb} GB free; #{family.label} needs #{needed} GB to build#{also}: remove old OVAs from storage/images")
    end

    # Packer keeps every ISO it downloads, each family's in its own folder. Only the newest point release's is needed again:
    # a new one empties that family's.
    def prune_iso_cache(family, version)
      root = self.class::PACKER_CACHE.()
      cache = root.join(family.key)
      # What was kept beside the folders, before each family had its own.
      root.children.reject { ImageFamilies.keys.include?(_1.basename.to_s) }.each { FileUtils.rm_rf(_1) } if root.directory?
      marker = cache.join(".version")
      return if marker.file? && marker.read == version

      FileUtils.rm_rf(cache)
      FileUtils.mkdir_p(cache)
      marker.write(version)
    end

    # The installer's answers for this build alone, on the preseed server's volume under a random name, removed when the
    # build ends. Rendered from the template at the commit with the one value it takes: the build password's SHA-512 crypt hash.
    def with_preseed(dir, http, source)
      template = dir.join(source.template)
      shown = Pathname("images").join(source.family.template).dirname.join(source.template)
      raise Runs::Failure.new("error", "the repository has no #{shown}") unless template.file?

      text = template.read.gsub("${build_password_hash}") { @build_password.crypt("$6$#{SecureRandom.alphanumeric(16)}$") }
      raise Runs::Failure.new("error", "#{shown} takes only build_password_hash") if text.include?("${") || text.include?("%{")

      name = SecureRandom.hex(16)
      source.answers(name, text).each do |file, content|
        path = self.class::PRESEEDS.().join(file)
        FileUtils.mkdir_p(path.dirname)
        File.write(path, content, perm: 0o644) # read by the preseed server, as another user
      end
      yield "http://#{http[:ip]}:#{http[:port]}/#{source.answers_path(name)}"
    ensure
      FileUtils.rm_rf([ self.class::PRESEEDS.().join(name), self.class::PRESEEDS.().join("#{name}.cfg") ]) if name
    end

    # The folder of the family's template at the commit, images/ or one in it, where Packer runs, with nothing that would
    # set Packer variables behind the worker's back: an auto-loaded variable file outranks the environment the passwords are given in.
    def images_dir(workspace, family)
      template = workspace.join("repo/images", family.template)
      raise Runs::Failure.new("error", "the repository has no images/#{family.template}") unless template.file?

      dir = template.dirname
      auto = dir.glob("*.auto.pkrvars.{hcl,json}").map { _1.relative_path_from(workspace.join("repo")).to_s }
      raise Runs::Failure.new("error", "#{auto.to_sentence} would set build variables from git: values come from the worker (ADR 0012)") if auto.any?

      dir
    end

    def packer(log, workspace, dir, image, source, iso, preseed_url)
      vsphere = @integrations["vsphere"].settings
      env = packer_env(workspace, vsphere, source.family)
      tool = command(log, timeout: self.class::PACKER_TIMEOUT)
      with_plugin_dir { tool.run(%w[packer init .], env:, chdir: dir.to_s) }
      started_after = @run.log_lines.unscope(:order).maximum(:position).to_i
      status = tool.run([ "packer", "build", "-color=false", "-on-error=cleanup", "-var=image_version=#{image.version}", "-var=#{source.version_variable}=#{iso.version}",
                          "-var=iso_checksum=#{iso.sha256}", "-var=output_root=#{self.class::IMAGES.()}", "-var=insecure_connection=false",
                          "-var=vsphere_server=#{vsphere.fetch('server')}", "-var=vsphere_user=#{vsphere.fetch('user')}",
                          "-var=preseed_url=#{preseed_url}", *("-var=network=#{@network}" if @network), *admin_user_var, "." ], env:, chdir: dir.to_s, allow_failure: true)
      return if status.zero?

      if checksum_mismatch?(started_after)
        raise Runs::Failure.new("check_failed", "the ISO's SHA-256 didn't match #{source.sums}: the build stopped before installing anything", exit_status: status)
      end
      why = ": #{source.stalled}" if source.stalled && @run.log_lines.where("position > ?", started_after).where("text ~* ?", NO_ADDRESS_YET).exists?
      raise Runs::Failure.new("exit_status", "packer build exited with status #{status}#{why}", exit_status: status)
    end

    # The VM access user, whom the image gives passwordless sudo (tasks/sudo.yml). Unset: the template's default.
    def admin_user_var
      user = Integration.for("vm_access").settings["user"]
      user.present? ? [ "-var=admin_user=#{user}" ] : []
    end

    # Packer's own ISO check failed, and nothing was provisioned: the OS was never installed (review R93-5).
    def checksum_mismatch?(after)
      lines = @run.log_lines.where("position > ?", after)
      lines.where("text ~* ?", CHECKSUM_MISMATCH).exists? && !lines.where("text ~* ?", PROVISIONED).exists?
    end

    def packer_env(workspace, vsphere, family)
      FileUtils.mkdir_p([ workspace.join("tmp"), self.class::IMAGES.(), self.class::PACKER_PLUGINS.(), self.class::PACKER_CACHE.().join(family.key) ])
      base_env(workspace).merge(
        "CHECKPOINT_DISABLE" => "1", "PACKER_NO_COLOR" => "1", "PACKER_CONFIG_DIR" => workspace.join("home").to_s, "TMPDIR" => workspace.join("tmp").to_s,
        "PACKER_PLUGIN_PATH" => self.class::PACKER_PLUGINS.().to_s, "PACKER_CACHE_DIR" => self.class::PACKER_CACHE.().join(family.key).to_s,
        "PKR_VAR_vsphere_password" => @credentials["vsphere"], "PKR_VAR_build_password" => @build_password
      ).merge(trust_vsphere(workspace, vsphere))
    end

    # One packer init at a time writes the shared plugin folder.
    def with_plugin_dir(&)
      File.open(self.class::PACKER_PLUGINS.().join(".lock"), File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        yield
      end
    end

    # What the build recorded: Packer's manifest names the OVA; its SHA-256 is checked against the file beside it.
    def record!(image, dir, workspace)
      output = self.class::IMAGES.().join(image.version)
      ova = output.join("#{image.version}.ova")
      raise Runs::Failure.new("error", "packer finished without #{ova.basename}") unless ova.file? && output.join("#{ova.basename}.sha256").file?
      raise Runs::Failure.new("error", "Packer's manifest doesn't name #{ova.basename}") unless manifest_ova(dir) == ova.to_s

      listed = output.join("#{ova.basename}.sha256").read[/\A[0-9a-f]{64}/]
      actual = sha256(ova)
      raise Runs::Failure.new("check_failed", "#{ova.basename}'s SHA-256 isn't the one written beside it: the image is not recorded") unless listed && listed == actual

      packages = output.join("packages.txt")
      list = packages.file? ? packages.read.lines.map(&:strip).grep(/\A[a-z0-9][a-z0-9+.:-]* \S+\z/).join("\n") : ""
      image.update!(ova_path: ova.to_s, ova_sha256: actual, packages: list, package_count: list.lines.size)
    end

    # The release the test boot verifies and the build records: the latest Fleet Security serves, for any family (the gate
    # installs nothing, ADR 0020), read before Packer starts. When the releases can't be read, the weekly build still
    # goes on (review of #337): the agent check is skipped, the log says why, and no agent version is recorded.
    def agent_release!(image, log)
      version = Integrations::FleetReleases.versions.first
      image.update!(agent_version: version)
      log.console("Fleet agent #{version}: the latest release Fleet Security serves, which the test boot verifies.")
    rescue Integrations::FleetReleases::Unreadable => e
      log.console("Fleet agent: Fleet Security's releases can't be read (#{e.message}), so the test boot skips the agent check and the image records no agent version.")
    end

    # In chunks, with a heartbeat between them: hashing a multi-GB OVA takes longer than a run may go silent (R93-8).
    def sha256(path)
      digest = Digest::SHA256.new
      File.open(path, "rb") do |file|
        while (chunk = file.read(self.class::HASH_CHUNK))
          digest << chunk
          @run.beat!
        end
      end
      digest.hexdigest
    end

    def manifest_ova(dir)
      manifest = JSON.parse(dir.join("manifest.json").read)
      path = Array(manifest["builds"]).last&.dig("custom_data", "ova_path").to_s
      Pathname(path).cleanpath.to_s
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    # A failed build leaves no partial image behind, and says why on its Image.
    def recording_failure(image)
      yield
    rescue StandardError => e
      FileUtils.rm_rf(self.class::IMAGES.().join(image.version)) if image.version.match?(Image::VERSION)
      image.update!(state: "failed", failure: e.is_a?(Runs::Failure) ? masked(e.message) : "the build stopped (#{e.class.name.demodulize})")
      raise
    end

    # The gates (P3-GATES, ADR 0014): a throwaway VM from the OVA, its report read through guestinfo, and the VM destroyed
    # whatever happened. Records each gate on the image; a failed one fails the build, naming it.
    def test_boot!(image, workspace, log)
      name = "test-#{image.version}"
      family = ImageFamilies.fetch(image.family)
      vars = family.baseline_gate? ? [ "-var=baseline=#{family.key}" ] : []
      gates, destroyed = throwaway_vm(name, image, workspace, log, title: "Test boot", vars:) do |reader, report|
        next unless Runs::ImageSource.for(family).checks_user_data? && report["cloud_init"] == "ok"

        report["cloud_init"] = user_data_left(reader, name)
      end
      log.console("Test boot: cloud-init finished with warnings: #{gates['warnings']}.") if gates["warnings"]
      record_gates!(image, gates.merge("cleanup" => destroyed ? "ok" : "#{name} couldn't be removed: remove it in the ESXi host client"))
    end

    # "ok", or that the VM's user data can still be read on the host: cloud-init writes over it in the first boot (redact),
    # as it holds what a new instance is given. Never what it says.
    def user_data_left(reader, name)
      reading = reader.read(name, prefix: "userdata")
      return "couldn't check that the user data was written over: the host has no #{name}" unless reading

      left = reading.values["guestinfo.userdata"].to_s
      [ "", "---" ].include?(left) ? "ok" : "the host can still read the user data it gave the instance: cloud-init didn't write over it"
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      "couldn't check that the user data was written over: #{e.message}"
    end

    # What a build on IMAGE_BUILD_NETWORK needs, tried from a VM there and to it, and said plainly before Packer starts.
    # Made from an image that was built already, the default first; with none there is nothing to try it with.
    def check_network!(image, http, workspace, log)
      built = Image.built.current.of_family(image.family)
      from = [ Image.default(image.family), *built.order(built_at: :desc) ].compact.find { File.file?(_1.ova_path) }
      return log.console("Network #{@network} isn't checked: there is no image yet to make a VM from.") unless from

      name = "check-#{image.version}"
      address = ssh = unread = nil
      found, destroyed = throwaway_vm(name, from, workspace, log, title: "Network check", agent_version: image.agent_version, vars: [ "-var=check_preseed=#{http[:ip]}:#{http[:port]}" ]) do |reader, report|
        next unless report["reach"]

        address = reader.ipv4(name)
        ssh = address && ssh_opens?(address)
      rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
        unread = "couldn't read the VM over the vSphere API: #{e.message}"
      end
      problem = unread ? "Network #{@network} couldn't be checked: #{unread}" : network_problem(found, address, ssh)
      left = "#{name} couldn't be removed: remove it in the ESXi host client" unless destroyed
      raise Runs::Failure.new("check_failed", "#{[ problem, left ].compact.join('. ')}. Nothing was built.") if problem || left

      log.console("Network #{@network}: a VM there reaches what a build needs, and the worker reaches it.")
    end

    # Whether the worker reaches the VM's SSH, as Packer must: a few tries, since sshd may still be starting.
    def ssh_opens?(address)
      3.times.any? do |try|
        pause(5) if try.positive?
        Socket.tcp(address, 22, connect_timeout: 5) { true }
      rescue SystemCallError, IO::TimeoutError
        false
      end
    end

    def network_problem(found, address, ssh)
      return "A VM on network #{@network} got no address: see docs/runbooks/image-tenant.md" if found["boots"] == NO_ADDRESS
      return "Network #{@network} couldn't be checked: #{found['boots']}" unless found["boots"] == "ok"
      return "Network #{@network} couldn't be checked: #{found['cloud_init']}" unless found["reach"]

      return "A VM on network #{@network} got no address: see docs/runbooks/image-tenant.md" unless address

      [ ("VMs on network #{@network} can't reach #{found['reach']}" unless found["reach"] == "ok"),
        ("the console can't reach VMs on network #{@network} over SSH" unless ssh) ].compact.join(", and ").presence&.then { "#{_1.upcase_first}: see docs/runbooks/image-tenant.md" }
    end

    # Makes a VM from the image with tf-config/test-boot, reads its report and destroys it, whatever happened. Returns
    # [ what it reported, whether it is gone ]. The block is given the report, which it may add to, while the VM is there.
    def throwaway_vm(name, image, workspace, log, title:, agent_version: image.agent_version, vars: [])
      root = workspace.join(TEST_ROOT)
      raise Runs::Failure.new("error", "the repository has no tf-config/test-boot: the image can't be test-booted") unless root.join("main.tf").file?

      refuse_bound_values!(workspace, root)
      vsphere = @integrations["vsphere"].settings
      vars = [ *var_files(workspace, root), "-var=name=#{name}", "-var=image_ovf=#{image.ova_path}", "-var=disk_gb=#{self.class::TEST_DISK_GB}",
               *("-var=fleet_agent_version=#{agent_version}" if agent_version), *("-var=image_network=#{@network}" if @network), *vars,
               *Runs::ImageSource.for(ImageFamilies.fetch(image.family)).test_boot_vars,
               "-var=vsphere_server=#{vsphere.fetch('server')}", "-var=vsphere_user=#{vsphere.fetch('user')}" ]
      env = terraform_env(workspace).compact # local state: no state bucket credential
      tool = terraform_tool(log)
      terraform_init(log, root, env)
      log.console("#{title}: creating #{name} from #{image.version}#{" on #{@network}" if @network}.")
      before = @run.log_lines.unscope(:order).maximum(:position).to_i
      found = begin
        if tool.run([ "terraform", "apply", "-input=false", "-no-color", "-auto-approve", *vars ], env:, chdir: root.to_s, allow_failure: true).zero?
          watch(name, vsphere, log, title).tap { |report| yield guest_reader(vsphere), report if report["boots"] == "ok" }
        elsif @run.log_lines.where("position > ?", before).where("text LIKE ?", "%timeout waiting for an available IP address%").exists?
          { "boots" => NO_ADDRESS } # the vSphere provider's words: it waits five minutes for one, then fails the create
        else
          { "boots" => "Terraform couldn't create or start #{name}: see the log above" }
        end
      ensure
        # Whatever happened, and even when the run was ended meanwhile: the VM must not be left (R108-5).
        destroyed = destroy_test_vm(log, env, root, vars, title)
        log.console(destroyed ? "#{title}: #{name} removed." : "#{title}: #{name} couldn't be removed: remove it in the ESXi host client.")
      end
      [ found, destroyed ]
    end

    def guest_reader(vsphere) = VsphereGuestinfo.new(settings: vsphere, password: @credentials["vsphere"], beat: -> { @run.beat! || raise(Runs::Ended) })

    # A command that keeps the heartbeat but is never stopped because the run ended, so the destroy runs to its end. Its
    # own failure, or timeout, means the VM may be left.
    def destroy_test_vm(log, env, root, vars, title)
      tool = Runs::Command.new(log, on_tick: -> { @run.beat! || true }, timeout: self.class::TERRAFORM_TIMEOUT)
      tool.run([ "terraform", "destroy", "-input=false", "-no-color", "-auto-approve", *vars ], env:, chdir: root.to_s, allow_failure: true).zero?
    rescue StandardError => e
      log.console("#{title}: terraform destroy stopped (#{e.class.name.demodulize}).")
      false
    end

    # Polls the VM's guest tools and its report until the report is complete, or TEST_TIMEOUT passes. Each gate is "ok"
    # or why not. A few read errors in a row are ridden out; a refused sign-in, or the run ending, stops at once.
    def watch(name, vsphere, log, title)
      reader = guest_reader(vsphere)
      deadline = monotonic + self.class::TEST_TIMEOUT.to_i
      booted = started = false
      failures = 0
      loop do
        begin
          reading = reader.read(name, prefix: "opworks.test")
          failures = 0
        rescue VsphereGuestinfo::Refused
          raise
        rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
          failures += 1
          log.console("#{title}: couldn't read #{name} (#{e.message}).")
          raise if failures >= self.class::TEST_READ_FAILURES
        end
        booted ||= reading&.tools_running
        report = parse_report(reading&.values&.[]("guestinfo.opworks.test"))
        started ||= report.present?
        return { "boots" => "ok" }.merge(report.except("started")) if report.key?("cloud_init")
        break if monotonic > deadline

        pause(self.class::TEST_POLL)
      end
      timed_out(booted, started)
    rescue VsphereGuestinfo::Error, Integrations::Http::Unreachable => e
      { "boots" => "couldn't read the VM over the vSphere API: #{e.message}" }
    end

    def timed_out(booted, started)
      minutes = self.class::TEST_TIMEOUT.in_minutes.to_i
      return { "boots" => "its guest tools didn't start within #{minutes} minutes" } unless booted
      return { "boots" => "ok", "cloud_init" => "the checks started but didn't finish within #{minutes} minutes: cloud-init or the agent check hung" } if started

      { "boots" => "ok", "cloud_init" => "no report within #{minutes} minutes: the checks never ran, or the host keeps guests from writing guestinfo" }
    end

    # The report so far: {} before the VM writes one, { "started" => "ok" } while its checks run, then every gate.
    def parse_report(text)
      return {} if text.blank?

      report = JSON.parse(text)
      raise JSON::ParserError unless report.is_a?(Hash)
      return { "started" => "ok" } unless report.key?("cloud_init") || report.keys.intersect?(GATES.keys)

      [ "cloud_init", "disk", "agent", *(%w[baseline warnings reach] & report.keys) ].index_with { told(report[_1]) }
    rescue JSON::ParserError
      { "cloud_init" => "the VM's report wasn't JSON" }
    end

    # What the VM says of one gate, on one line of plain characters, as it goes to the log, the page and the alert. Only
    # "ok" as it stands passes.
    def told(said)
      return said if said == "ok"

      text = said.is_a?(String) ? said.scrub.gsub(/[^[:print:]]|\p{Cf}/, " ").squish.first(200) : ""
      [ "", "ok" ].include?(text) ? "not reported" : text
    end

    def record_gates!(image, gates)
      results = image.gate_labels.keys.index_with { gates[_1] || "not reached" }
      results["baseline"] = "not reported" if results["baseline"] == "not reached" && results["cloud_init"] == "ok" # the VM reports it with the others
      results["agent"] = SKIPPED if image.agent_version.nil? && results["boots"] == "ok" # no release to verify: skipped, not failed
      failed = results.find { |_, result| ![ "ok", SKIPPED ].include?(result) }&.first
      image.update!(gates: results.merge(gates.slice("warnings")), failed_gate: failed)
      return unless failed

      left = results["cleanup"] == "ok" || failed == "cleanup" ? "" : " And #{results['cleanup']}."
      raise Runs::Failure.new("check_failed", "failed the #{GATES.fetch(failed)} gate: #{results.fetch(failed)}.#{left}")
    end

    # Deletes the OVAs of builds nothing uses, older than the retention (P3-PROMOTE, FR-3.3). The default and the newest
    # build are always kept. Each is re-checked and marked retired under the lock before its folder goes (R114-6); an
    # error is logged and leaves the build that just passed alone (R114-5).
    # named: the OVAs main's files name (images_named). After a restore from a backup (OPS-CONSOLE-RECOVERY) the records
    # may not know an instance that runs from one yet, and without its file no plan of its tenant works.
    def retire_unused(log, named, family)
      Image.retirable(family: family.key).each do |old|
        next log.console("Kept #{old.version}: a file on main names it.") if named.include?(old.ova_path)

        folder = self.class::IMAGES.().join(old.version)
        next unless old.retire!

        FileUtils.rm_r(folder, secure: true) if folder.exist?
        log.console("Retired #{old.version}: nothing uses it, and it is older than #{Image.retention.in_weeks.to_i} weeks.")
      rescue StandardError => e
        log.console("Couldn't remove #{old.version}'s OVA (#{e.class.name.demodulize}: #{e.message}). Delete #{folder} by hand.")
      end
    rescue StandardError => e
      log.console("Skipped retiring old images: #{e.class.name.demodulize}: #{e.message}.")
    end

    # Every OVA a file of an instance names, on main as cloned.
    def images_named(workspace) = workspace.glob("repo/tf-config/{projects,tenants}/*/*.tf").flat_map { _1.read.scan(/^\s*ovf_path\s*=\s*"([^"]+)"/) }.flatten.to_set

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def pause(seconds) = sleep(seconds)
  end
end
