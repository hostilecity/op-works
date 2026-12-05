module Runs
  # The weekly image (P3-BUILD, FR-3.1, ADR 0005): packer build of images/ at main's current commit, from the latest
  # Debian 13 point release. It records what was built on an Image.
  #
  # - **The ISO.** Its SHA-256 is read from Debian's SHA256SUMS over HTTPS before the build and handed to Packer, which
  #   checks the downloaded ISO against it before uploading it. A mismatch stops the build before anything is installed.
  # - **vSphere.** The password goes in Packer's environment only. The host's certificate is checked against the
  #   integration's pin, or the system's CAs, never skipped (insecure_connection = false).
  # - **Preseed.** The build VM fetches it over HTTP from the worker, at IMAGE_BUILD_HTTP (the console host's LAN address
  #   and the port its worker publishes). The build user's password is new for each build, masked, and never stored.
  # - **Output.** The OVA lands on the worker's volume (storage/images/<version>/), and its SHA-256 is checked again
  #   after packing. A failed build removes its partial output, and Packer removes the build VM (-on-error=cleanup).
  class ImageBuildJob < RunJob
    include TerraformWork

    job_type "image_build"
    parameter :image, :choice, in: %w[debian13]

    NEEDED = %w[github vsphere].freeze
    PACKER_TIMEOUT = 3.hours
    IMAGES = -> { Rails.root.join("storage/images") }
    PACKER_PLUGINS = -> { Rails.root.join("storage/packer-plugins") }
    PACKER_CACHE = -> { Rails.root.join("storage/packer-cache") }
    SUMS_URL = "https://cdimage.debian.org/cdimage/release/current/amd64/iso-cd/SHA256SUMS".freeze
    NETINST = /^(?<sha256>[0-9a-f]{64}) [ *]debian-(?<version>13\.\d{1,3}\.\d{1,3})-amd64-netinst\.iso$/
    HTTP = /\A(?<ip>(?:\d{1,3}\.){3}\d{1,3}):(?<port>\d{2,5})\z/
    CHECKSUM_MISMATCH = /checksums? (?:did not|didn't|does not|don't) match/i
    AGENT_VERSION = /^\s*fleet_agent_version\s*=\s*"(\d{1,4}\.\d{1,4}\.\d{1,4})"/

    def secrets_for(_run)
      open_integrations!
      @build_password = SecureRandom.alphanumeric(32)
      { "github_token" => @credentials["github"], "github_header" => @git_auth, "vsphere_password" => @credentials["vsphere"], "build_password" => @build_password }
    end

    def execute(run, log)
      raise Runs::Failure.new("refused", "another image build is running: one at a time") if Run.where(job_type: "image_build", state: "running").where.not(id: run.id).exists?

      http = preseed_address
      image = Image.create!(version: Image.next_version, build_run: run)
      log.console("Building #{image.version}.")
      recording_failure(image) do
        iso = latest_iso
        image.update!(debian_version: iso[:version], iso_url: iso[:url], iso_sha256: iso[:sha256])
        log.console("Debian #{iso[:version]}: #{iso[:url]}, SHA-256 #{iso[:sha256]} (from Debian's SHA256SUMS).")
        in_workspace(run) do |workspace|
          commit = clone(log, workspace)
          image.update!(commit_sha: commit)
          run.update_columns(commit_sha: commit)
          dir = images_dir(workspace)
          packer(log, workspace, dir, image, iso, http)
          record!(image, dir, workspace)
          log.console("Built #{image.version}: #{image.ova_path} (SHA-256 #{image.ova_sha256}), #{image.package_count} packages.")
        end
      end
    end

    private

    def preseed_address
      match = HTTP.match(ENV["IMAGE_BUILD_HTTP"].to_s)
      return match if match && match[:ip].split(".").all? { _1.to_i <= 255 } && (1024..65_535).cover?(match[:port].to_i)

      raise Runs::Failure.new("error", "IMAGE_BUILD_HTTP isn't set as <LAN address>:<port>: the build VM can't fetch its preseed from the worker (console/README.md, Deploy)")
    end

    # The latest Debian 13 point release and its netinst ISO's SHA-256, from Debian's SHA256SUMS.
    def latest_iso
      response = Integrations::Http.new(beat: -> { @run.beat! }).get(SUMS_URL, headers: { "Accept" => "text/plain" })
      raise Runs::Failure.new("error", "Debian's SHA256SUMS answered HTTP #{response.status}") unless response.ok?

      found = response.body.each_line.filter_map { NETINST.match(_1.strip) }.first
      raise Runs::Failure.new("error", "Debian's SHA256SUMS lists no Debian 13 netinst ISO (a new major release? images are Debian 13)") unless found

      { version: found[:version], sha256: found[:sha256],
        url: "https://cdimage.debian.org/cdimage/release/#{found[:version]}/amd64/iso-cd/debian-#{found[:version]}-amd64-netinst.iso" }
    rescue Integrations::Http::Unreachable => e
      raise Runs::Failure.new("error", "couldn't read Debian's SHA256SUMS: #{e.message}")
    end

    # images/ at the commit, with nothing that would set Packer variables behind the worker's back: an auto-loaded
    # variable file outranks the environment the passwords are given in.
    def images_dir(workspace)
      dir = workspace.join("repo/images")
      raise Runs::Failure.new("error", "the repository has no images/debian13.pkr.hcl") unless dir.join("debian13.pkr.hcl").file?

      auto = dir.glob("*.auto.pkrvars.{hcl,json}").map { "images/#{_1.basename}" }
      raise Runs::Failure.new("error", "#{auto.to_sentence} would set build variables from git: values come from the worker (ADR 0012)") if auto.any?

      dir
    end

    def packer(log, workspace, dir, image, iso, http)
      vsphere = @integrations["vsphere"].settings
      env = packer_env(workspace, vsphere)
      tool = command(log, timeout: self.class::PACKER_TIMEOUT)
      with_plugin_dir { tool.run(%w[packer init .], env:, chdir: dir.to_s) }
      status = tool.run([ "packer", "build", "-color=false", "-on-error=cleanup", "-var=image_version=#{image.version}", "-var=debian_version=#{iso[:version]}",
                          "-var=iso_checksum=#{iso[:sha256]}", "-var=output_root=#{self.class::IMAGES.()}", "-var=insecure_connection=false",
                          "-var=vsphere_server=#{vsphere.fetch('server')}", "-var=vsphere_user=#{vsphere.fetch('user')}",
                          "-var=http_ip=#{http[:ip]}", "-var=http_port=#{http[:port]}", "." ], env:, chdir: dir.to_s, allow_failure: true)
      return if status.zero?

      if @run.log_lines.where("text ~* ?", CHECKSUM_MISMATCH.source).exists?
        raise Runs::Failure.new("check_failed", "the ISO's SHA-256 didn't match Debian's SHA256SUMS: the build stopped before installing anything", exit_status: status)
      end
      raise Runs::Failure.new("exit_status", "packer build exited with status #{status}", exit_status: status)
    end

    def packer_env(workspace, vsphere)
      FileUtils.mkdir_p([ workspace.join("tmp"), self.class::IMAGES.(), self.class::PACKER_PLUGINS.(), self.class::PACKER_CACHE.() ])
      base_env(workspace).merge(
        "CHECKPOINT_DISABLE" => "1", "PACKER_NO_COLOR" => "1", "PACKER_CONFIG_DIR" => workspace.join("home").to_s, "TMPDIR" => workspace.join("tmp").to_s,
        "PACKER_PLUGIN_PATH" => self.class::PACKER_PLUGINS.().to_s, "PACKER_CACHE_DIR" => self.class::PACKER_CACHE.().to_s,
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
      @run.beat!
      actual = Digest::SHA256.file(ova).hexdigest
      raise Runs::Failure.new("check_failed", "#{ova.basename}'s SHA-256 isn't the one written beside it: the image is not recorded") unless listed && listed == actual

      packages = output.join("packages.txt")
      list = packages.file? ? packages.read.lines.map(&:strip).grep(/\A[a-z0-9][a-z0-9+.:-]* \S+\z/).join("\n") : ""
      image.update!(state: "built", ova_path: ova.to_s, ova_sha256: actual, packages: list, package_count: list.lines.size, built_at: Time.current,
                    agent_version: workspace.join("repo/tf-config/shared.tfvars").then { _1.file? ? _1.read[AGENT_VERSION, 1] : nil })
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
      image.update!(state: "failed", failure: e.is_a?(Runs::Failure) ? e.message : "the build stopped (#{e.class.name.demodulize})")
      raise
    end
  end
end
