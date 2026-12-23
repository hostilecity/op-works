module Runs
  # Whether an image's tag names another build in its registry than the one on the instance (SERVICE-TABS-DOCKER). Asked
  # without signing in, so only of public images, and only of the two registries below: an image's name comes from the
  # instance and never chooses which host the worker talks to. Nothing is pulled. Not known is nil.
  class ImageTags
    REGISTRIES = { "docker.io" => [ "https://auth.docker.io/token?service=registry.docker.io", "https://registry-1.docker.io" ], "ghcr.io" => [ "https://ghcr.io/token?service=ghcr.io", "https://ghcr.io" ] }.freeze
    REPOSITORY = %r{\A[a-z0-9]+(?:[._-]+[a-z0-9]+)*(?:/[a-z0-9]+(?:[._-]+[a-z0-9]+)*)+\z}
    TAG = /\A\w[\w.-]{0,127}\z/
    ACCEPT = %w[application/vnd.oci.image.index.v1+json application/vnd.docker.distribution.manifest.list.v2+json application/vnd.oci.image.manifest.v1+json application/vnd.docker.distribution.manifest.v2+json].join(", ").freeze
    MOST = 10

    def initialize(beat: -> { })
      @http = Integrations::Http.new(timeout: 5, beat:)
      @asked = {}
    end

    # digests: those the instance has the image under.
    def newer?(image, digests)
      return nil if digests.empty?

      there = @asked.fetch(image) { @asked.size < MOST ? @asked[image] = digest(image) : nil }
      there && digests.exclude?(there)
    end

    private

    def digest(image)
      registry, repository, tag = parts(image)
      return nil unless REGISTRIES.key?(registry) && REPOSITORY.match?(repository) && TAG.match?(tag)

      auth, base = REGISTRIES.fetch(registry)
      token = @http.get("#{auth}&scope=repository:#{repository}:pull")
      return nil unless token.ok? && (value = token.json["token"]).is_a?(String)

      answer = @http.get("#{base}/v2/#{repository}/manifests/#{tag}", headers: { "Authorization" => "Bearer #{value}", "Accept" => ACCEPT })
      answer.ok? ? "sha256:#{OpenSSL::Digest::SHA256.hexdigest(answer.body)}" : nil
    rescue Integrations::Http::Unreachable, URI::InvalidURIError
      nil
    end

    # [registry, repository, tag], as Docker reads an image's name.
    def parts(image)
      path, tag = image.match(%r{\A(.+?)(?::([^/:]+))?\z}).captures
      first, rest = path.split("/", 2)
      registry, repository = rest && first.match?(/[.:]|\Alocalhost\z/) ? [ first, rest ] : [ "docker.io", path ]
      repository = "library/#{repository}" if registry == "docker.io" && repository.exclude?("/")
      [ registry, repository, tag || "latest" ]
    end
  end
end
