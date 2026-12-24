require "base64"
require "digest"
require "fileutils"
require "pathname"

module Runs
  # The providers terraform init installs, from this worker when it has them (TERRAFORM-PROVIDER-MIRROR). Terraform asks a
  # provider's registry which versions there are on every init of a fresh workspace, whatever its lock file and plugin
  # cache hold, so an unreachable registry failed every plan. Its installer asks every source a provider may come from,
  # and one that fails fails it: a filesystem_mirror alone isn't enough, the provider must also be kept from direct.
  #
  # So each init gets a CLI configuration of its own. A provider in the root's lock file comes from a folder in the
  # workspace with links to exactly the packages this worker has and the lock file accepts, and never from the network:
  # - its zip, as the registry gave it, kept under packages. Its SHA-256 is a zh: hash, which a lock file has for every
  #   platform, so one made on a Mac works here too.
  # - or its folder in Terraform's plugin cache, when the lock file has that folder's h1: hash. That is what a worker from
  #   before the zips has.
  # A locked provider that is missing, as after a new version is merged, is fetched once by terraform providers mirror,
  # which checks the registry's signature, and then kept. One that isn't in the lock file goes to the registry, so that init
  # records its hashes for every platform.
  #
  # The caller holds the plugin cache's lock. A zip gets its name only once it is whole and its hash is in the lock file, and
  # every use checks the hash again.
  class TerraformProviders
    Provider = Data.define(:address, :version, :hashes) do
      def host = address.split("/").first

      def name = address.split("/").drop(1).join("/")

      def to_s = "#{name} #{version}"

      def type = address.split("/").last

      # Where it is downloaded from: HashiCorp's own from its release site, others from their GitHub releases.
      def hosts = [ host, *(name.start_with?("hashicorp/") ? %w[releases.hashicorp.com] : %w[github.com release-assets.githubusercontent.com]) ]

      def zip(platform) = "#{address}/terraform-provider-#{type}_#{version}_#{platform}.zip"

      def folder(platform) = "#{address}/#{version}/#{platform}"

      def zip_hashes = hashes.grep(/\Azh:/)
    end

    LOCKED = /^provider "([a-z0-9.-]+\/[a-z0-9_-]+\/[a-z0-9_-]+)" \{\n(.*?)^\}/mi
    PLATFORM = "linux_#{RUBY_PLATFORM.match?(/aarch64|arm64/) ? 'arm64' : 'amd64'}".freeze
    # What the fetch needs of init's environment: no credential.
    FETCH_ENV = %w[HOME CHECKPOINT_DISABLE TF_IN_AUTOMATION TF_CLI_CONFIG_FILE].freeze

    # root: the folder init runs in. env: init's, whose TF_CLI_CONFIG_FILE this writes, in a folder of the workspace.
    # packages: the zips kept on this worker, on the workspace's volume.
    def initialize(root:, env:, packages:, platform: PLATFORM)
      @root = Pathname(root)
      @env = env
      @packages = Pathname(packages)
      @cache = Pathname(env.fetch("TF_PLUGIN_CACHE_DIR"))
      @config = Pathname(env.fetch("TF_CLI_CONFIG_FILE"))
      @platform = platform
      @folder = @config.dirname.join("providers", Digest::SHA256.hexdigest(@root.expand_path.to_s).first(12)) # the root's own: several may share a workspace
    end

    # Init's environment, once every locked provider is on this worker. run: runs a command, as Runs::Command#run. Raises
    # Runs::Failure when one is missing and can't be fetched. locks: init may add a provider to the lock file.
    def prepare(run:, say: ->(_) { }, locks: false)
      found = here
      missing = locked - found.keys
      if missing.any?
        say.("This worker doesn't have #{missing.join(', ')} yet: fetching.")
        fetch(missing, run)
        found = here
      end
      configure(found)
      cache? && !locks ? @env : @env.except("TF_PLUGIN_CACHE_DIR")
    end

    # The root's lock file's, but for one with no zip hash to know its package by, which init gets as it always has.
    def locked
      @locked ||= begin
        file = @root.join(".terraform.lock.hcl")
        text = file.file? && !file.symlink? ? file.read : ""
        text.scan(LOCKED).filter_map do |address, body|
          version = body[/^\s*version\s*=\s*"([0-9A-Za-z.+-]+)"/, 1]
          Provider.new(address:, version:, hashes: body.scan(/"((?:h1|zh):[^"]+)"/).flatten).then { _1 if version && _1.zip_hashes.any? }
        end
      end
    end

    # A folder's h1: hash, as Terraform and Go's modules make it: the SHA-256 of its files' SHA-256s and names, in order.
    def self.folder_hash(folder)
      files = Dir.glob("**/*", File::FNM_DOTMATCH, base: folder.to_s).select { File.file?(File.join(folder, _1)) }.sort
      "h1:#{Base64.strict_encode64(Digest::SHA256.digest(files.map { "#{Digest::SHA256.file(File.join(folder, _1)).hexdigest}  #{_1}\n" }.join))}"
    end

    private

    # { provider => [ its path in a mirror, what is there ] } for each locked one this worker has.
    def here
      locked.to_h do |provider|
        zip = @packages.join(provider.zip(@platform))
        next [ provider, [ provider.zip(@platform), zip ] ] if accepted?(provider, zip)

        [ provider, (provider.folder(@platform).then { [ _1, @cache.join(_1) ] } if cached(provider) == :accepted) ]
      end.compact
    end

    def accepted?(provider, zip) = zip.file? && provider.zip_hashes.include?("zh:#{Digest::SHA256.file(zip).hexdigest}")

    # Whether the plugin cache has it: nil, :accepted, or :refused when the lock file doesn't have its hash (made on another
    # platform, or the folder is half written).
    def cached(provider)
      (@cached ||= {})[provider] ||= begin
        folder = @cache.join(provider.folder(@platform))
        folder.directory? ? (provider.hashes.include?(self.class.folder_hash(folder)) ? :accepted : :refused) : :none
      end
    end

    # Terraform writes a cached provider again when the lock file lacks its hash, which another run may be using: such an
    # init, and one that adds a provider to the lock file, unpacks into its own workspace instead.
    def cache? = locked.none? { cached(_1) == :refused }

    # The missing ones alone, named exactly, in a folder of their own: no module, state or credential is read.
    def fetch(missing, run)
      folder = Pathname("#{@folder}-fetch")
      FileUtils.rm_rf(folder)
      FileUtils.mkdir_p(folder)
      wanted = missing.each_with_index.map { |provider, i| %(    p#{i} = {\n      source  = "#{provider.address}"\n      version = "#{provider.version}"\n    }\n) }.join
      folder.join("main.tf").write("terraform {\n  required_providers {\n#{wanted}  }\n}\n")
      status = run.([ "terraform", "providers", "mirror", "-platform=#{@platform}", "mirror" ], env: @env.slice(*FETCH_ENV), chdir: folder.to_s, allow_failure: true)
      got, left = missing.partition { folder.join("mirror", _1.zip(@platform)).file? }
      strange = got.reject { |provider| keep(provider, folder.join("mirror", provider.zip(@platform))) }
      raise Runs::Failure.new("error", "the registry's #{strange.join(', ')} isn't the one the root's lock file has: nothing was run") if strange.any?
      return if left.empty?

      raise Runs::Failure.new("error", "this worker doesn't have #{left.join(', ')} yet, and couldn't fetch #{left.one? ? 'it' : 'them'}: see the log. If it couldn't connect, it needs outbound rules to " \
                                       "#{left.flat_map(&:hosts).uniq.join(', ')} (443). Nothing was run", exit_status: status)
    ensure
      FileUtils.rm_rf(folder) if folder
    end

    def keep(provider, zip)
      return false unless accepted?(provider, zip)

      kept = @packages.join(provider.zip(@platform))
      FileUtils.mkdir_p(kept.dirname)
      part = kept.dirname.join(".part")
      FileUtils.mv(zip, part, force: true) # a copy, on another volume
      File.rename(part, kept)
      true
    end

    def configure(found)
      mirror = @folder
      FileUtils.rm_rf(mirror)
      found.each_value do |path, package|
        FileUtils.mkdir_p(mirror.join(path).dirname)
        File.symlink(package.expand_path, mirror.join(path))
      end
      names = found.keys.map { "\"#{_1.address}\"" }.join(", ")
      @config.write(found.empty? ? "" : <<~HCL)
        provider_installation {
          filesystem_mirror {
            path    = "#{mirror.expand_path}"
            include = [#{names}]
          }
          direct {
            exclude = [#{names}]
          }
        }
      HCL
    end
  end
end
