module Runs
  # Where a family's image is installed from, and how its installer is answered (ADR 0020, UBI-TEMPLATE): what differs
  # between the OSes for Runs::ImageBuildJob, which does the rest.
  class ImageSource
    # version: the point release. sha256: from the OS's SHA256SUMS.
    Iso = Data.define(:version, :sha256, :url)

    def self.for(family) = { "debian" => Debian, "ubuntu" => Ubuntu }.fetch(family.os).new(family)

    attr_reader :family

    def initialize(family) = @family = family

    # The newest point release's ISO. beat: called as the lists are read. repo: the repository at the build's commit.
    # check: runs a tool, and returns its exit status.
    def latest(beat:, repo:, check:)
      list = read(sums_url, beat:)
      verify!(list, beat:, repo:, check:)
      found = list.scrub.each_line.filter_map { iso.match(_1.strip) }.max_by { Gem::Version.new(_1[:version]) }
      raise Failure.new("error", none_listed) unless found

      Iso.new(version: found[:version], sha256: found[:sha256], url: url(found[:version]))
    end

    # What a build reads of the repository beside its template, from the template's folder.
    def needs = [ template ]

    # What the test boot is told of the family, past its own defaults (tf-config/test-boot): none for Debian's.
    def test_boot_vars = []

    # Whether the test boot also checks, on the host, that its VM's user data was written over.
    def checks_user_data? = false

    # What to look at when the build VM never got an address, so nothing says how its install failed; or nil.
    def stalled = nil

    # Whose list it is, as a message names it.
    def sums = "#{os_name}'s SHA256SUMS"

    # The same on an image's page, with what was checked of it.
    def listed = sums

    private

    def read(url, beat:)
      name = "#{os_name}'s #{url.split('/').last}"
      response = Integrations::Http.new(beat:).get(url, headers: { "Accept" => "text/plain" })
      raise Failure.new("error", "#{name} answered HTTP #{response.status}") unless response.ok?

      response.body
    rescue Integrations::Http::Unreachable => e
      raise Failure.new("error", "couldn't read #{name}: #{e.message}")
    end

    # Debian 13's netinst, whose list is trusted for coming from Debian over HTTPS, and a preseed.
    class Debian < ImageSource
      SUMS_URL = "https://cdimage.debian.org/cdimage/release/current/amd64/iso-cd/SHA256SUMS".freeze
      ISO = /^(?<sha256>[0-9a-f]{64}) [ *]debian-(?<version>13\.\d{1,3}\.\d{1,3})-amd64-netinst\.iso$/

      def os_name = "Debian"

      def version_variable = "debian_version"

      def template = "http/preseed.cfg.pkrtpl"

      # What the preseed server serves for a build, under its random name, and the path the installer is given.
      def answers(name, text) = { "#{name}.cfg" => text }

      def answers_path(name) = "#{name}.cfg"

      private

      def sums_url = SUMS_URL

      def iso = ISO

      def verify!(*, **) = nil

      def url(version) = "https://cdimage.debian.org/cdimage/release/#{version}/amd64/iso-cd/debian-#{version}-amd64-netinst.iso"

      def none_listed = "Debian's SHA256SUMS lists no Debian 13 netinst ISO (a new major release? images are Debian 13)"
    end

    # Ubuntu's live server ISO of the family's release, whose list must be signed by Ubuntu's CD image key, and an
    # autoinstall, which the installer reads from a folder (cloud-init's NoCloud).
    class Ubuntu < ImageSource
      # "Ubuntu CD Image Automatic Signing Key (2012)": ubuntu.com/tutorials/how-to-verify-ubuntu gives it.
      FINGERPRINT = "843938DF228D22F7B3742BC0D94AA3F0EFE21092".freeze
      KEYRING = "images/keys/ubuntu-cdimage.gpg".freeze
      # ESM is attached to an instance, never to an image, which every clone would share (ADR 0022).
      PRO = /pro\s+attach|ubuntu[-_]pro|ubuntu[-_]advantage/i

      def os_name = "Ubuntu"

      def version_variable = "os_version"

      def listed = "#{sums}, whose signature was checked"

      ARCHIVES = %w[archive.ubuntu.com:80 security.ubuntu.com:80].freeze

      def template = "http/user-data.pkrtpl"

      def test_boot_vars = [ "-var=guest_id=#{family.guest_id}", "-var=archives=#{ARCHIVES.to_json}" ]

      def checks_user_data? = true

      def needs = [ *super, "../keys/ubuntu-cdimage.gpg", "../scripts/wait-first-boot.sh" ]

      # The installer stops on its error, and Packer sees only that no address came.
      def stalled = "the install didn't finish. The VM's screen showed why, until it was removed. Look first at whether its network reaches #{ARCHIVES.to_sentence}: docs/runbooks/ubuntu-image.md"

      def answers(name, text)
        raise Failure.new("error", "the autoinstall would attach Ubuntu Pro to the image: it is attached per instance (ADR 0022)") if PRO.match?(text)

        { "#{name}/user-data" => text, "#{name}/meta-data" => "" }
      end

      def answers_path(name) = "#{name}/"

      private

      def base = "https://releases.ubuntu.com/#{family.release}"

      def sums_url = "#{base}/SHA256SUMS"

      def iso = /^(?<sha256>[0-9a-f]{64}) [ *]ubuntu-(?<version>#{Regexp.escape(family.release)}(?:\.\d{1,2})?)-live-server-amd64\.iso$/

      def url(version) = "#{base}/ubuntu-#{version}-live-server-amd64.iso"

      def none_listed = "no Ubuntu #{family.release} live-server ISO in SHA256SUMS"

      # gpgv's own words go to the log. What it found is read from its status lines, not its exit status, which is 0 for a
      # key that has expired and isn't for a list that a second key signed too. GOODSIG is only for a key that is neither
      # expired nor revoked.
      def verify!(list, beat:, repo:, check:)
        keyring = repo.join(KEYRING)
        raise Failure.new("error", "the repository has no #{KEYRING}") unless keyring.file?

        signature = read("#{sums_url}.gpg", beat:)
        Dir.mktmpdir("sums", repo.dirname) do |dir|
          dir = Pathname(dir)
          dir.join("SHA256SUMS").binwrite(list)
          dir.join("SHA256SUMS.gpg").binwrite(signature)
          check.call([ "gpgv", "--status-fd", "1", "--keyring", keyring.to_s, "SHA256SUMS.gpg", "SHA256SUMS" ], chdir: dir.to_s, stdout_to: dir.join("status").to_s)
          said = dir.join("status").read.scrub.lines.map { _1.delete_prefix("[GNUPG:] ").split }
          good = said.any? { _1.first == "GOODSIG" && _1[1] == FINGERPRINT.last(16) } && said.any? { _1.first == "VALIDSIG" && _1.last == FINGERPRINT }
          next if good && said.none? { _1.first == "BADSIG" }

          raise Failure.new("check_failed", "Ubuntu's SHA256SUMS isn't signed by Ubuntu's key (#{FINGERPRINT}): the build stopped before downloading the ISO")
        end
      end
    end
  end
end
