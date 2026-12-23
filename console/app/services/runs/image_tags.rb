module Runs
  # Whether an image's tag names another build in its registry than the one on the instance (SERVICE-TABS-DOCKER). Asked
  # without signing in, so only of public images, and only of the two registries below: an image's name comes from the
  # instance and never chooses which host the worker talks to. Not known is nil.
  #
  # Nothing is pulled, and nothing counts as one: a HEAD of the manifest, which Docker Hub doesn't count against its limit
  # for an address (100 pulls in 6 hours), where a GET would, and deploys share that address. Each image is asked about once
  # a day at most for each build of it that instances have, so an instance that was just updated is asked about anew.
  class ImageTags
    REGISTRIES = { "docker.io" => [ "https://auth.docker.io/token?service=registry.docker.io", "https://registry-1.docker.io" ], "ghcr.io" => [ "https://ghcr.io/token?service=ghcr.io", "https://ghcr.io" ] }.freeze
    REPOSITORY = %r{\A[a-z0-9]+(?:[._-]+[a-z0-9]+)*(?:/[a-z0-9]+(?:[._-]+[a-z0-9]+)*)+\z}
    TAG = /\A\w[\w.-]{0,127}\z/
    ACCEPT = %w[application/vnd.oci.image.index.v1+json application/vnd.docker.distribution.manifest.list.v2+json application/vnd.oci.image.manifest.v1+json application/vnd.docker.distribution.manifest.v2+json].join(", ").freeze
    DIGEST = /\Asha256:\h{64}\z/
    AGAIN_AFTER = 1.day

    def initialize(beat: -> { }) = @http = Integrations::Http.new(timeout: 5, beat:)

    # digests: those the instance has the image under.
    def newer?(image, digests)
      return nil if digests.empty?

      there = Rails.cache.fetch("image_tag:#{image}:#{digests.sort.join(',')}", expires_in: AGAIN_AFTER) { digest(image).to_s }
      digests.exclude?(there) if there.present?
    end

    private

    def digest(image)
      registry, repository, tag = parts(image)
      return nil unless REGISTRIES.key?(registry) && REPOSITORY.match?(repository) && TAG.match?(tag)

      auth, base = REGISTRIES.fetch(registry)
      token = @http.get("#{auth}&scope=repository:#{repository}:pull")
      return nil unless token.ok? && (value = token.json["token"]).is_a?(String)

      answer = @http.head("#{base}/v2/#{repository}/manifests/#{tag}", headers: { "Authorization" => "Bearer #{value}", "Accept" => ACCEPT })
      answer.header("docker-content-digest").to_s[DIGEST] if answer.ok?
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
