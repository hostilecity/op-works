# The service catalog (P4-ROLES, FR-4.1, ADR 0009): one entry per role in ansible/roles/, from its meta/console.yml.
# Read from a checkout of the repository (the worker's clone, or the repository in specs); the console never edits it.
# Inputs are a closed set of types, so a form (P4-INSTALL) and the inventory (ansible/inventory.py) check them alike.
class ServiceCatalog
  ROLES = "ansible/roles".freeze
  NAME = /\A[a-z][a-z0-9_]{0,62}\z/
  INSTALLERS = %w[ansible cloud-init].freeze
  # identifier: a PostgreSQL or Docker name. identifiers: a non-empty list of them, none twice. labels: the same for
  # runner labels (lowercase, digits, hyphens). repository: a GitHub owner/name. subnet24: a private IPv4 /24. secret:
  # the name of an environment variable the run reads it from, never the value. choice: one of the input's choices. time:
  # HH:MM, UTC. count: a whole number from 1 to 3650. label: one name of that form. routes: Cloudflare Tunnel's routes
  # (CLOUDFLARE-TUNNEL-SERVICE), a non-empty list of { hostname, vm, port, scheme }, no hostname twice. release: a fleet
  # agent release, X.Y.Z, which the form offers from Fleet Security (Integrations::FleetReleases, owner 2026-12-17).
  # runner_target: a GitHub runner install's one target, org:<login> or repo:<owner>/<name> (RUNNER-REGISTRATION-SCOPE),
  # which the form offers from the GitHub App integration's last passing test (Integrations::GithubApp). unix_user: a
  # Linux user name, never root or one of the input's reserved names. A count may set its max (up to 3650); an input may
  # be fixed: set at install, never changed by an edit; and have a default, which an install fills in when it is left blank.
  # volume (VOLUME-ROLES, ADR 0017's amendment): a placeable path, the name of one of the instance's volumes it is on, left
  # out when it stays on the system disk at its default_path; on a volume it is /srv/<volume>/<folder>, a folder no other
  # input in the catalog has, so services share a volume. Always fixed (set at install only) and never required.
  # hostname (PLAUSIBLE-SERVICE): one public hostname a service is opened at, as a route's (HOSTNAME).
  TYPES = %w[identifier identifiers labels label repository subnet24 secret choice time count routes release runner_target unix_user volume hostname time_zone].freeze
  TIME = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/
  IDENTIFIER = /\A[a-z_][a-z0-9_]{0,62}\z/
  LABEL = /\A[a-z][a-z0-9-]{0,62}\z/
  REPOSITORY = %r{\A[A-Za-z0-9-]{1,39}/[A-Za-z0-9._-]{1,100}\z}
  ENV_NAME = /\A[A-Z][A-Z0-9_]{0,62}\z/
  RELEASE = /\A\d{1,4}\.\d{1,4}\.\d{1,4}\z/
  RUNNER_TARGET = %r{\A(?:org:[A-Za-z0-9][A-Za-z0-9-]{0,38}|repo:[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100})\z}
  UNIX_USER = /\A[a-z_][a-z0-9_-]{0,31}\z/
  MAX_COUNT = 3650
  # A hostname input, and a route's hostname: lowercase labels under a top-level domain, no wildcard (ansible/inventory.py has the same).
  HOSTNAME = /\A(?=.{1,253}\z)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/
  SCHEMES = %w[https http].freeze
  ROUTE_KEYS = %w[hostname vm port scheme].freeze
  # The marketplace's closed lists (SERVICES-MARKETPLACE, ADR 0009 amendment): a card's category, which groups and filters
  # it, and its icon, one of the console's own glyphs (no vendor logos, FR-S.6).
  CATEGORIES = { "runtime" => "Runtime", "databases" => "Databases", "security" => "Security", "ci" => "CI/CD", "networking" => "Networking", "monitoring" => "Monitoring",
                 "storage" => "Storage", "mail" => "Mail", "agents" => "Agents" }.freeze
  ICONS = %w[container database runner agent network monitor storage mail box tunnel shield].freeze
  # What Remove means (FLEET-AGENT-SERVICE, ADR 0009 amendment): stop_managing (the default) takes the service out of the
  # file and leaves it on the VM; uninstall also plays the role's uninstall tasks (fleet_agent_remove.yml).
  REMOVALS = %w[stop_managing uninstall].freeze
  # Image-family gates (ADR 0020): fleet_agent, offered only on a family a fleet agent release supports.
  FAMILY_GATES = %w[fleet_agent].freeze
  # The fleet agent: no tab of its own, its card links to Fleet Security and says whether the host is online there.
  FLEET_AGENT = "fleet_agent".freeze
  # Cloudflare Tunnel (CLOUDFLARE-TUNNEL-SERVICE): its tunnel and routes' records are Terraform beside its services file
  # (Generated::TunnelFile), so its install, routes and Remove each change both.
  TUNNEL = "cloudflare_tunnel".freeze
  # PostgreSQL's setting for apps on other instances too (POSTGRES-LISTEN), by its role and input: OTHERS, or left out for those on its
  # own alone. It comes with a port and, between rails, a rule, so it is never a field of its settings.
  USED_BY = %w[postgres used_by].freeze
  OTHERS = "other_instances".freeze
  # The GitHub runner (RUNNER-REGISTRATION-SCOPE): its target is chosen from the GitHub App integration's last test, so it
  # is installed from an instance's Services tab, not a request's Services step, and its apply mints its runners' tokens.
  RUNNER = "github_runner".freeze
  FIELDS = %w[name title version description installed_by depends_on inputs ports check uninstall category icon part_of removes family_gate egress summary platforms reach reach_note].freeze
  INPUT_FIELDS = %w[label type required together_with description choices max reserved fixed default default_path folder].freeze
  # The image families a role that lists none installs on (UBI-ROLES, ADR 0020 section 8): it was only ever run on Debian 13.
  # ansible/inventory.py has the same.
  PLATFORMS = %w[debian13].freeze
  # A volume input's folder on a volume, and its path on the system disk.
  FOLDER = %r{\A[a-z0-9][a-z0-9._-]{0,62}(?:/[a-z0-9][a-z0-9._-]{0,62}){0,3}\z}
  ABSOLUTE_PATH = %r{\A(?:/(?!\.\.?(?:/|\z))[A-Za-z0-9._-]+)+\z}

  class Invalid < StandardError; end

  # category and icon are optional (a role without them shows under All, with the box glyph); part_of names the role this
  # one is configured through: it has no card or tab of its own and is added and removed with that role.
  # removes: what Remove means (REMOVALS). family_gate: the gate an image family must pass (FAMILY_GATES), or nil. reach:
  # what the service must reach out of its tenant (ServiceDestination), and reach_note: what to know of it where only rules let
  # anything out. egress was the same in words: an entry recorded before SERVICE-REACH may still have it. summary:
  # what it is in one short line, for Request instance's cards; the description without one. platforms: the image families
  # it was run on, which are the only ones it installs on.
  Entry = Data.define(:name, :title, :version, :description, :installed_by, :depends_on, :inputs, :ports, :check, :uninstall, :category, :icon, :part_of,
                      :removes, :family_gate, :summary, :platforms, :reach, :reach_note) do
    def initialize(removes: "stop_managing", family_gate: nil, summary: nil, platforms: PLATFORMS, reach: [], reach_note: nil, **rest) = super

    def short = summary || description

    def ansible? = installed_by == "ansible"

    # Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE): a card made by the console, not a role, built as generated Terraform.
    def terraform? = installed_by == "terraform"

    def uninstalls? = removes == "uninstall"

    def agent? = name == FLEET_AGENT

    def tunnel? = name == TUNNEL

    def runner? = name == RUNNER

    # The inputs an edit keeps as installed (fixed: true): the GitHub runner's user, and every placeable path.
    def fixed_inputs = inputs.select { |_, spec| spec["fixed"] == true }.keys

    # Its settings: the inputs a form types, every one but its placeable paths and who uses it.
    def settings = inputs.reject { |input, spec| spec["type"] == "volume" || [ name, input ] == USED_BY }

    # Its placeable paths (VOLUME-ROLES): { input => spec } of its volume inputs.
    def placements = inputs.select { |_, spec| spec["type"] == "volume" }

    # Where a placeable path is: on the volume named, in its folder, else at its default path on the system disk.
    def placed_path(input, volume) = volume.present? ? "/srv/#{volume}/#{inputs.dig(input, 'folder')}" : inputs.dig(input, "default_path")

    # How the console names a placeable path beside other services': "PostgreSQL data directory".
    def placement_label(input) = "#{title} #{inputs.dig(input, 'label').to_s.sub(/\A[A-Z](?![A-Z])/, &:downcase)}"

    # Its tab's label: Cloudflare Tunnel's is Tunnel, Cloudflare Access's Access Control (owner, 2026-12-17); the others'
    # their title.
    def tab_title = if tunnel? then "Tunnel" elsif terraform? then "Access Control" else title end

    # A tab of its own once applied: every service Ansible installs but the fleet agent, and Cloudflare Access.
    def tab? = (ansible? && !agent?) || terraform?

    # Why a VM of the image family (a key, or nil when unknown) can't have it, or nil (ADR 0020): its role doesn't list the
    # family, or no fleet agent release supports it yet. A VM whose family isn't known is offered it: the agent's own preflight refuses an OS it
    # doesn't support, and changes nothing.
    def family_refusal(family)
      return nil unless family

      found = ImageFamilies[family]
      return "Not available on #{found&.label || family} yet" unless platforms.include?(family)
      return nil unless family_gate

      "No agent release supports #{found.label} yet" if found.fleet_agent_since.nil?
    end

    def card? = part_of.nil?

    def category_label = CATEGORIES[category]
  end

  attr_reader :entries, :data

  # The catalog in a checkout of the repository (root), or as the worker last recorded it from main (StoredCatalog#data):
  # { role => its meta/console.yml as a mapping }, checked the same way.
  def self.from_data(data) = new(nil, data:)

  def initialize(root, data: nil)
    @data = data || Pathname(root).join(ROLES).glob("*/meta/console.yml").sort.to_h do |path|
      [ path.dirname.dirname.basename.to_s, YAML.safe_load_file(path) ]
    end
    raise Invalid, "the catalog must map roles to their entries" unless @data.is_a?(Hash)

    @entries = @data.sort.to_h { |role, entry_data| [ role, entry(role, entry_data) ] }
    @entries.each_value do |entry|
      unknown = entry.depends_on - @entries.keys
      raise Invalid, "#{entry.name} depends on #{unknown.join(', ')}, not in the catalog" if unknown.any?
      next unless entry.part_of

      parent = @entries[entry.part_of]
      raise Invalid, "#{entry.name} is part of #{entry.part_of}, not in the catalog" unless parent
      raise Invalid, "#{entry.name} is part of #{entry.part_of}, which is itself part of another" if parent.part_of
      raise Invalid, "#{entry.name} is part of #{entry.part_of}, so it depends on it" unless entry.depends_on.include?(entry.part_of)
    end
    # What a role needs must install wherever it does.
    @entries.each_value do |entry|
      entry.depends_on.each do |needed|
        missing = entry.platforms - @entries[needed].platforms
        raise Invalid, "#{entry.name} lists #{missing.join(', ')}, which #{needed}, which it needs, doesn't" if missing.any?
      end
    end
    # Each placeable path's folder is its own across the catalog, so services can share a volume (VOLUME-ROLES).
    folders = @entries.values.flat_map { |entry| entry.placements.map { |input, spec| [ spec["folder"], "#{entry.name}.#{input}" ] } }
    folders.group_by(&:first).each { |folder, owners| raise Invalid, "#{owners.map(&:last).join(' and ')} share the folder #{folder}" if owners.size > 1 }
    # Nor inside another's, which would hold it.
    folders.each do |folder, owner|
      inner = folders.find { |other, _| other.start_with?("#{folder}/") }
      raise Invalid, "#{inner.last}'s folder #{inner.first} is inside #{owner}'s, #{folder}" if inner
    end
  end

  # The entries the marketplace shows as cards: every one not part of another.
  def cards = entries.values.select(&:card?)

  # The roles configured through name (part_of), added and removed with it.
  def parts_of(name) = entries.values.select { _1.part_of == name }

  def fetch(name) = entries.fetch(name) { raise Invalid, "#{name} isn't in the catalog" }

  # The inputs a service is given, checked against its entry: { input => value } for the services file, or Invalid.
  def check_inputs(name, given)
    entry = fetch(name)
    raise Invalid, "#{name} isn't a service Ansible installs" unless entry.ansible?
    raise Invalid, "#{name}'s inputs must be a mapping" unless given.is_a?(Hash)

    unknown = given.keys - entry.inputs.keys
    raise Invalid, "#{name} has no input #{unknown.join(', ')}" if unknown.any?

    entry.inputs.each do |key, spec|
      raise Invalid, "#{name}.#{key} is required" if spec["required"] && !given.key?(key)
      partner = spec["together_with"]
      raise Invalid, "#{name}.#{key} and #{name}.#{partner} are set together" if partner && given.key?(key) != given.key?(partner)
      raise Invalid, "#{name}.#{key} isn't a valid #{spec['type']}" if given.key?(key) && !valid?(spec["type"], given[key], spec)
    end
    given
  end

  # A whole instance's services, { role => inputs }: each checked, and each one's dependencies on the same instance. Both
  # Generated::ServicesFile.new and .read use it, as ansible/inventory.py does the same (R116-11).
  def check_services(services)
    raise Invalid, "must map services to their inputs" unless services.is_a?(Hash)

    services.each { |service, inputs| check_inputs(service, inputs || {}) }
    services.each_key do |service|
      missing = fetch(service).depends_on - services.keys
      raise Invalid, "#{service} needs #{missing.join(', ')} on the same instance" if missing.any?
    end
    services
  end

  private

  def entry(role, data)
    raise Invalid, "#{role}: its catalog entry must be a mapping" unless data.is_a?(Hash)
    raise Invalid, "#{role}: unknown fields #{(data.keys - FIELDS).join(', ')}" if (data.keys - FIELDS).any?
    raise Invalid, "#{role}: name must be #{role}" unless data["name"] == role && NAME.match?(role)
    raise Invalid, "#{role}: installed_by must be one of #{INSTALLERS.join(', ')}" unless INSTALLERS.include?(data["installed_by"])
    raise Invalid, "#{role}: version must be a whole number" unless data["version"].is_a?(Integer) && data["version"].positive?
    %w[title description check uninstall].each { |field| raise Invalid, "#{role}: #{field} is required" if data[field].to_s.strip.empty? }

    inputs = data["inputs"] || {}
    raise Invalid, "#{role}: inputs must be a mapping" unless inputs.is_a?(Hash)
    inputs.each { |key, spec| check_spec(role, inputs, key, spec) }
    raise Invalid, "#{role}: a role cloud-init installs takes no inputs" if data["installed_by"] == "cloud-init" && inputs.any?
    raise Invalid, "#{role}: category must be one of #{CATEGORIES.keys.join(', ')}" if data.key?("category") && !CATEGORIES.key?(data["category"])
    raise Invalid, "#{role}: icon must be one of #{ICONS.join(', ')}" if data.key?("icon") && !ICONS.include?(data["icon"])
    raise Invalid, "#{role}: part_of must name another role" if data.key?("part_of") && !(NAME.match?(data["part_of"].to_s) && data["part_of"] != role)
    raise Invalid, "#{role}: removes must be one of #{REMOVALS.join(', ')}" if data.key?("removes") && !REMOVALS.include?(data["removes"])
    raise Invalid, "#{role}: family_gate must be one of #{FAMILY_GATES.join(', ')}" if data.key?("family_gate") && !FAMILY_GATES.include?(data["family_gate"])
    raise Invalid, "#{role}: platforms must list image families: #{ImageFamilies.keys.join(', ')}" if data.key?("platforms") && !platforms?(data["platforms"])
    raise Invalid, "#{role}: reach_note must be one line of 1 to 160 characters" if data.key?("reach_note") && !line?(data["reach_note"], 160)
    raise Invalid, "#{role}: summary must be one line of 1 to 80 characters" if data.key?("summary") && !line?(data["summary"])

    Entry.new(name: role, title: data["title"], version: data["version"], description: data["description"], installed_by: data["installed_by"],
              depends_on: Array(data["depends_on"]), inputs:, ports: Array(data["ports"]), check: data["check"], uninstall: data["uninstall"],
              category: data["category"], icon: data["icon"] || "box", part_of: data["part_of"], removes: data["removes"] || "stop_managing",
              family_gate: data["family_gate"], summary: data["summary"], platforms: data["platforms"] || PLATFORMS,
              reach: reach(role, data, inputs), reach_note: data["reach_note"])
  end

  def platforms?(value) = value.is_a?(Array) && value.any? && value.uniq == value && (value - ImageFamilies.keys).empty?

  def line?(value, length = 80) = value.is_a?(String) && value.strip.length.between?(1, length) && value.lines.one?

  def reach(role, data, inputs)
    given = data.fetch("reach", [])
    raise Invalid, "#{role}: reach must list destinations" unless given.is_a?(Array)

    given.each_with_index.map do |destination, i|
      ServiceDestination.parse(destination, inputs:, platforms: data["platforms"] || PLATFORMS)
    rescue ArgumentError => e
      raise Invalid, "#{role}: its destination #{i + 1} #{e.message}"
    end
  end

  def check_spec(role, inputs, key, spec)
    raise Invalid, "#{role}.#{key}: input names are lowercase identifiers" unless IDENTIFIER.match?(key.to_s)
    raise Invalid, "#{role}.#{key}: must be a mapping" unless spec.is_a?(Hash)
    raise Invalid, "#{role}.#{key}: unknown fields #{(spec.keys - INPUT_FIELDS).join(', ')}" if (spec.keys - INPUT_FIELDS).any?
    raise Invalid, "#{role}.#{key}: type must be one of #{TYPES.join(', ')}" unless TYPES.include?(spec["type"])
    raise Invalid, "#{role}.#{key}: label is required" if spec["label"].to_s.strip.empty?
    if spec["type"] == "choice"
      raise Invalid, "#{role}.#{key}: a choice lists its choices" unless spec["choices"].is_a?(Array) && spec["choices"].any? && spec["choices"].all? { _1.is_a?(String) && IDENTIFIER.match?(_1) }
    elsif spec.key?("choices")
      raise Invalid, "#{role}.#{key}: only a choice has choices"
    end
    partner = spec["together_with"]
    raise Invalid, "#{role}.#{key}: together_with must name an input that names it back" if partner && inputs.dig(partner, "together_with") != key
    raise Invalid, "#{role}.#{key}: max is for a count, a whole number from 1 to #{MAX_COUNT}" if spec.key?("max") && !(spec["type"] == "count" && spec["max"].is_a?(Integer) && spec["max"].between?(1, MAX_COUNT))
    raise Invalid, "#{role}.#{key}: reserved is for a unix_user, a list of user names" if spec.key?("reserved") && !(spec["type"] == "unix_user" && list_of?(spec["reserved"], UNIX_USER))
    raise Invalid, "#{role}.#{key}: fixed is true or false" if spec.key?("fixed") && ![ true, false ].include?(spec["fixed"])
    raise Invalid, "#{role}.#{key}: its default isn't a valid #{spec['type']}" if spec.key?("default") && !valid?(spec["type"], spec["default"], spec)
    check_volume_spec(role, key, spec)
  end

  # A placeable path (VOLUME-ROLES): fixed, never required, with its path on the system disk and its folder on a volume.
  def check_volume_spec(role, key, spec)
    if spec["type"] != "volume"
      raise Invalid, "#{role}.#{key}: default_path and folder are for a volume" if spec.key?("default_path") || spec.key?("folder")

      return
    end
    raise Invalid, "#{role}.#{key}: a volume is fixed, set at install" unless spec["fixed"] == true
    raise Invalid, "#{role}.#{key}: a volume isn't required: its path stays on the system disk without one" if spec["required"]
    raise Invalid, "#{role}.#{key}: a volume has no default" if spec.key?("default")
    raise Invalid, "#{role}.#{key}: default_path must be an absolute path" unless spec["default_path"].is_a?(String) && ABSOLUTE_PATH.match?(spec["default_path"])
    raise Invalid, "#{role}.#{key}: folder must be a relative path of lowercase names" unless spec["folder"].is_a?(String) && FOLDER.match?(spec["folder"])
  end

  def valid?(type, value, spec = {})
    case type
    when "choice" then value.is_a?(String) && Array(spec["choices"]).include?(value)
    when "time" then value.is_a?(String) && TIME.match?(value)
    when "time_zone" then value.is_a?(String) && TimeZones.names.include?(value)
    when "release" then value.is_a?(String) && RELEASE.match?(value)
    when "count" then value.is_a?(Integer) && (1..spec.fetch("max", MAX_COUNT)).cover?(value)
    when "runner_target" then value.is_a?(String) && RUNNER_TARGET.match?(value)
    when "unix_user" then value.is_a?(String) && UNIX_USER.match?(value) && value != "root" && Array(spec["reserved"]).exclude?(value)
    when "identifier" then value.is_a?(String) && IDENTIFIER.match?(value)
    when "volume" then value.is_a?(String) && Generated::InstanceFile::VOLUME_NAME.match?(value)
    when "identifiers" then list_of?(value, IDENTIFIER)
    when "labels" then list_of?(value, LABEL)
    when "label" then value.is_a?(String) && LABEL.match?(value)
    when "routes" then routes?(value)
    when "hostname" then value.is_a?(String) && HOSTNAME.match?(value)
    when "repository" then value.is_a?(String) && REPOSITORY.match?(value)
    when "subnet24" then subnet24?(value)
    when "secret" then value.is_a?(Hash) && value.keys == [ "secret" ] && value["secret"].is_a?(String) && ENV_NAME.match?(value["secret"])
    end
  end

  def routes?(value)
    return false unless value.is_a?(Array) && value.any? && value.all? { _1.is_a?(Hash) && _1.keys.sort == ROUTE_KEYS.sort }

    value.map { _1["hostname"] }.uniq.size == value.size && value.all? do |route|
      route.values_at("hostname", "vm").all?(String) && HOSTNAME.match?(route["hostname"]) && Generated::InstanceFile::NAME.match?(route["vm"]) && route["port"].is_a?(Integer) &&
        (1..65_535).cover?(route["port"]) && SCHEMES.include?(route["scheme"])
    end
  end

  def list_of?(value, pattern) = value.is_a?(Array) && value.any? && value.all? { _1.is_a?(String) && pattern.match?(_1) } && value.uniq.size == value.size

  def subnet24?(value)
    return false unless value.is_a?(String)

    network = IPAddr.new(value)
    network.ipv4? && network.prefix == 24 && network.private? && "#{network}/24" == value
  rescue IPAddr::InvalidAddressError
    false
  end
end
