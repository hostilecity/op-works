# The image families in config/image_families.yml (ADR 0020, UBI-FAMILIES): Debian 13, Ubuntu 26.04 LTS. Each builds
# weekly on its own version sequence, with its own default and retention. A family's key is its version prefix.
module ImageFamilies
  KEY = /\A[a-z][a-z0-9]{1,15}\z/
  OSES = %w[debian ubuntu].freeze
  # What Runs::ImageBuildJob can build. An enabled family of another OS is refused at boot, so the schedule never queues a
  # build that can only fail.
  BUILDS = %w[debian ubuntu].freeze
  # config/console.yml's default_image, which requests use before the first promotion, is Debian 13's.
  DEFAULT_IMAGE = "debian13"
  ENDING_DAYS = 90
  VERSION_NUMBER = /\A\d+\.\d+\.\d+\z/

  Family = Data.define(:key, :label, :os, :release, :guest_id, :template, :support_ends, :enabled, :fleet_agent_since, :free_needed_gb, :baseline_gate) do
    # On: built every Sunday, watched by the alerts, and its images can be promoted and used.
    def enabled? = enabled

    # Whether an image that differs from the family's baseline fails its build (UBI-GATES). Off, it isn't compared.
    def baseline_gate? = baseline_gate

    # What the worker can build when asked, on or off.
    def buildable? = BUILDS.include?(os)

    # Past its support end: not offered for new VMs, and its VMs are warned about.
    def supported?(on: Date.current) = on <= support_ends

    # From 90 days before its support ends, which its VMs are warned about too (UBI-REQUEST; owner, 2026-12-27).
    def ending?(on: Date.current) = supported?(on:) && (support_ends - on).to_i <= ENDING_DAYS

    # What there is to say of its support, or nil: "ends in 60 days", "has ended".
    def support_warning(on: Date.current)
      return "has ended" unless supported?(on:)
      return unless ending?(on:)

      days = (support_ends - on).to_i
      days.zero? ? "ends today" : "ends in #{days} #{'day'.pluralize(days)}"
    end

    # Why no VM may be made on it now, or nil, whatever its images. A family that is off isn't shown in a request.
    def closed
      return "#{label} isn't offered any more." unless enabled?

      "#{label}'s support has ended." unless supported?
    end

    # Whether the fleet agent at this release installs on the family (FR-8.6): nil since means not yet.
    def fleet_agent?(version)
      since = fleet_agent_since
      return false if since.nil? || !VERSION_NUMBER.match?(version.to_s)

      Gem::Version.new(version) >= Gem::Version.new(since)
    end

    def to_s = label
  end

  module_function

  # Every family, in the file's order, keyed by its key.
  def all = (@all ||= parse(Rails.configuration.x.image_families.fetch(:families)))

  def keys = all.keys

  def fetch(key) = all.fetch(key.to_s) { raise ArgumentError, "unknown image family #{key.inspect}" }

  def [](key) = all[key.to_s]

  def enabled = all.values.select(&:enabled?)

  def enabled_keys = enabled.map(&:key)

  # The keys Runs::ImageBuildJob accepts. One that is off builds only when somebody asks.
  def buildable_keys = all.values.select(&:buildable?).map(&:key)

  # The families a guest ID can only mean one of, guest ID => key (a request or a plan never needs it; kept for the
  # backfill of hand-built VMs, which leaves a shared ID unknown).
  def by_guest_id = all.values.group_by(&:guest_id).filter_map { |id, families| [ id, families.first.key ] if families.one? }.to_h

  # At boot (config/initializers/image_families.rb): the file parses, every enabled family is one the worker can build,
  # and no family that images or instances still name has been removed. Templates are checked by a spec, not here: the
  # console's image has no images/ folder (the worker clones the repository to build).
  def check!
    all.each_value do |family|
      raise ArgumentError, "config/image_families.yml #{family.key}: #{family.os} images can't be built yet, so it can't be enabled" if family.enabled? && !family.buildable?
    end
    used = (Image.distinct.pluck(:family) + Instance.where.not(family: nil).distinct.pluck(:family)).uniq - keys
    raise ArgumentError, "config/image_families.yml no longer has #{used.sort.to_sentence}, which images or instances still use: retire them first" if used.any?
  rescue ActiveRecord::NoDatabaseError, ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished
    nil # before the database exists (db:create, db:schema:load), only the file is checked
  end

  def reset! = (@all = nil)

  def parse(raw)
    raise ArgumentError, "config/image_families.yml has no families" unless raw.is_a?(Hash) && raw.any?

    raw.to_h { |key, values| [ key.to_s, family(key.to_s, values.to_h.symbolize_keys) ] }
  end

  def family(key, values)
    bad = ->(why) { raise ArgumentError, "config/image_families.yml #{key}: #{why}" }
    bad.("the key must be 2 to 16 lowercase letters and digits, starting with a letter") unless KEY.match?(key)
    bad.("os must be one of #{OSES.join(', ')}") unless OSES.include?(values[:os].to_s)
    bad.("guest_id must be a vSphere guest ID") unless Generated::InstanceFile::GUEST_ID.match?(values[:guest_id].to_s)
    bad.("template must be a .pkr.hcl file in images/, or in a folder there") unless values[:template].to_s.match?(%r{\A([a-z0-9_-]+/)?[a-z0-9_-]+\.pkr\.hcl\z})
    bad.("enabled must be true or false") unless [ true, false ].include?(values[:enabled])
    bad.("baseline_gate must be true or false") unless [ true, false ].include?(values[:baseline_gate])
    support = values[:support_ends]
    support = Date.iso8601(support.to_s) unless support.is_a?(Date)
    since = values[:fleet_agent_since]
    bad.("fleet_agent_since must be a release like 0.4.2, or empty") unless since.nil? || VERSION_NUMBER.match?(since.to_s)
    bad.("free_needed_gb must be a number of GB") unless values[:free_needed_gb].is_a?(Integer) && values[:free_needed_gb].positive?
    bad.("label and release are required") if values[:label].to_s.strip.empty? || values[:release].to_s.strip.empty?

    Family.new(key:, label: values[:label].to_s, os: values[:os].to_s, release: values[:release].to_s, guest_id: values[:guest_id].to_s,
               template: values[:template].to_s, support_ends: support, enabled: values[:enabled], fleet_agent_since: since&.to_s, free_needed_gb: values[:free_needed_gb], baseline_gate: values[:baseline_gate])
  rescue Date::Error
    raise ArgumentError, "config/image_families.yml #{key}: support_ends must be a date (YYYY-MM-DD)"
  end
end
