# An instance's Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, FR-6.9, ADR 0025; mockups services-v3-cf-access*.html) as
# the console knows it: its generated access_control_<vm>.tf on main, from the last merged change that wrote or deleted
# it (as an access file's state is read, ChangeRequest.access_state), and the change open on it now. It is a marketplace
# card ("Cloudflare Access") and, once on main, the instance's Access Control tab. Nothing here changes anything: the
# changes are AccessControlRequest's and AccessListRequest's.
#
# A hostname's state on the tab: pending while an open change changes it; drifted when the tenant root's hourly plan has
# differences for its resources (shown on the Configuration card like any drift, ADR 0025 point 6); else protected.
class AccessControl
  SERVICE = "cloudflare_access".freeze
  TAB_TITLE = "Access Control".freeze
  SESSIONS = Generated::AccessControlFile::SESSIONS
  # The marketplace's card: no Ansible role, so not in the catalog. It is installed when its file is on main.
  ENTRY = ServiceCatalog::Entry.new(name: SERVICE, title: "Cloudflare Access", version: 1, installed_by: "terraform", depends_on: [], inputs: {}, ports: [],
                                    description: "Sign-in in front of this instance's hostnames: a one-time PIN to allowed email addresses, with paths that skip it.",
                                    check: "The tenant root's hourly plan", uninstall: "Remove protection from every hostname, then Remove", category: "security",
                                    icon: "shield", part_of: nil)

  Host = Data.define(:hostname, :allow, :session, :bypass) do
    def self.from(values) = new(**values.slice("hostname", "allow", "session", "bypass").transform_keys(&:to_sym))

    def session_words = SESSIONS.fetch(session, session)

    # As Cloudflare checks them: the most specific path first, so the longest.
    def ordered_bypass = bypass.sort_by { [ -_1.length, _1 ] }

    def to_file = { "hostname" => hostname, "allow" => allow, "session" => session, "bypass" => bypass }
  end

  # One row of the Hostnames card: the hostname, as main has it (nil while only a change adds it), its state, the change
  # open on it and its drift rows.
  Row = Data.define(:hostname, :host, :state, :change, :drift)

  attr_reader :instance

  def initialize(instance)
    @instance = instance
  end

  # The kinds that write or delete an instance's file: its own changes, its retire and its rename (INSTANCE-RENAME).
  # A services change writes one when it puts the app online (ChangeOnline).
  KINDS = %w[access_control services retire rename].freeze
  # Those that write one to add or change what it protects.
  WRITES = %w[access_control services].freeze

  # What main has, or had until a later change: not what was changed back on GitHub (ChangeRequest#end_access_off_main!).
  ON_MAIN = "change_requests.merged_at IS NOT NULL AND NOT (change_requests.kind = 'access_control' AND change_requests.state = 'superseded' AND change_requests.superseded_by_id IS NULL)".freeze

  # The changes that write or delete name's file in tenant's root.
  def self.changes_for(tenant, name)
    path = Generated::AccessControlFile.path_for(tenant, name)
    ChangeRequest.where(kind: KINDS)
                 .where("files @> ?::jsonb OR files @> ?::jsonb", [ { "access_control" => { "tenant" => tenant, "name" => name } } ].to_json, [ { "delete" => path } ].to_json)
  end

  # Each access-control file a change writes or deletes: [[path, hostnames, or nil for a deletion]].
  def self.entries(change)
    change.files.filter_map do |file|
      if (values = file["access_control"])
        [ Generated::AccessControlFile.path_for(values["tenant"], values["name"]), values["hostnames"] ]
      elsif file["delete"].to_s.match?(Generated::AccessControlFile::PATH)
        [ file["delete"], nil ]
      end
    end
  end

  # The Terraform modules of those files, by the root that has them: { tenant's key => ["module.access_control_<vm>"] }.
  def self.modules(change)
    entries(change).map { owner(_1.first) }.group_by(&:first).transform_values { |owners| owners.map { "module.access_control_#{_1.last}" } }
  end

  # The hostnames that a change takes the sign-in away from, as main had them before it.
  def self.taken_out(change)
    entries(change).flat_map do |path, hostnames|
      Array(before(change, path).first).pluck("hostname") - Array(hostnames).pluck("hostname")
    end
  end

  # What a file had before a change, the newest first: the hostnames of each change that main had, nil for one that deleted it.
  def self.before(change, path)
    earlier = changes_for(*owner(path)).where.not(id: change.id).where(ON_MAIN)
    earlier = earlier.where(merged_at: ...change.merged_at) if change.merged_at
    earlier.order(merged_at: :desc, id: :desc).map { |one| entries(one).find { _1.first == path }&.last }
  end

  # Whether main has nothing of a merged change any more, but what one of its files had before it: it was changed back on GitHub.
  # now: { path => its hostnames on main, nil without the file }. Anything else that main may have is not told apart, and is applied.
  def self.off_main?(change, now)
    entries(change).all? { |path, hostnames| now[path] != hostnames && [ *before(change, path), nil ].include?(now[path]) }
  end

  # Every access-control file as main has it: { path => hostnames }, files deleted since left out.
  def self.on_main
    ChangeRequest.where(kind: KINDS).where(ON_MAIN).order(:merged_at, :id)
                 .each_with_object({}) { |change, files| entries(change).each { |path, hostnames| files[path] = hostnames } }.compact
  end

  # The hostnames protected on main or in an open change: { hostname => [paths of the files that have it] }.
  def self.claims
    pending = ChangeRequest.pending.where(kind: WRITES).flat_map { entries(_1) }
    (on_main.to_a + pending).each_with_object(Hash.new { |h, k| h[k] = [] }) do |(path, hostnames), claims|
      Array(hostnames).each { claims[_1["hostname"]] |= [ path ] }
    end
  end

  # The hostnames that use a list on main: [[path, hostname]].
  def self.uses(list)
    on_main.flat_map { |path, hostnames| hostnames.select { _1["allow"] == list }.map { [ path, _1["hostname"] ] } }
  end

  # The tenant's key and the instance's name of a file's path.
  def self.owner(path)
    match = Generated::AccessControlFile::PATH.match(path)
    [ Tenants::Roots.key_at(match[:root]), match[:name] ]
  end

  def path = Generated::AccessControlFile.path_for(instance.tenant, instance.name)

  def changes = self.class.changes_for(instance.tenant, instance.name)

  # Main's hostnames, or nil when the file isn't on main.
  def main
    return @main if defined?(@main)

    last = changes.where(ON_MAIN).order(merged_at: :desc, id: :desc).first
    @main = last && self.class.entries(last).find { _1.first == path }&.last
  end

  def installed? = !main.nil?

  # Not its instance's rename, which every other change of the instance waits for (ChangeRequest.pending_for).
  def pending_change = (@pending_change ||= [ changes.pending.where.not(kind: "rename").order(:id).last ]).first

  # The one that another change here has to wait for: not one that is on main and stopped, whose place another takes
  # (AccessControlRequest), so that one which Cloudflare never accepts holds nothing.
  def blocking_change = (pending_change unless pending_change&.access_to_take_over?)

  # What the open change leaves: its hostnames, or nil when it deletes the file.
  def pending_state = pending_change && self.class.entries(pending_change).find { _1.first == path }&.last

  # Why it can't be installed here, or nil: it is generated Terraform in a new tenant's root (ADR 0025).
  def refusal
    return nil unless Tenants::Roots.legacy?(instance.tenant)

    "It needs a new tenant: move #{instance.name} into one first"
  end

  # The marketplace card's state (ServiceMarketplace).
  def card_state
    if pending_change
      return :removing if installed? && pending_state.nil?
      return :installing unless installed?
    end
    return :installed if installed?

    refusal ? :not_offered : :available
  end

  def hosts = Array(main).map { Host.from(_1) }

  # Whether a hostname's sign-in was ever applied, as far as the console knows without asking Cloudflare: by a change that wrote it or set
  # it up, by its tenant being put back since, or as Cloudflare's last test found it. Main having it says nothing of that.
  def in_place?(hostname)
    wrote = changes.where(ON_MAIN).order(merged_at: :desc, id: :desc).take_while { |change| Array(self.class.entries(change).find { _1.first == path }&.last).any? { _1["hostname"] == hostname } }
    return false if wrote.empty?

    again = ChangeRequest.where(state: "applied", updated_at: wrote.last.merged_at..)
    wrote.any? { _1.applied? || _1.signed_in? } || Integrations::Cloudflare.access&.app_domains.to_a.include?(hostname) ||
      again.putting_back(instance.tenant).exists? || again.merge(changes).any?(&:sets_up_access?)
  end

  def host(hostname) = hosts.find { _1.hostname == hostname }

  def pending_hosts = Array(pending_state).map { Host.from(_1) }

  def rows
    names = (hosts + pending_hosts).map(&:hostname).uniq
    names.map do |name|
      on_main = host(name)
      changed = pending_change && on_main != pending_hosts.find { _1.hostname == name }
      drift = drift_for(name)
      state = if changed then :pending elsif !in_place?(name) then :missing else drift.any? ? :drifted : :protected end
      Row.new(hostname: name, host: on_main, state:, change: (pending_change if changed || state == :missing), drift:)
    end
  end

  def module_address = "module.access_control_#{instance.name}"

  # The instance's drift rows for its Access resources, from the tenant root's hourly plan (Runs::TerraformPlan).
  def drift = instance.drift.select { _1["resource"].to_s.start_with?("#{module_address}.") }

  # The rows for one hostname's resources: its application, keyed by the hostname, and its bypass paths', by hostname
  # and path.
  def drift_for(hostname) = drift.select { _1["resource"].include?("[#{hostname.to_json}]") || _1["resource"].include?("[#{hostname.to_json.delete_suffix('"')}/") }

  def self.bucket = Integration.for("state_bucket").settings.to_h["bucket"]

  # The other access-control files in the instance's root, on main or in an open change: none, and the root's
  # variables.tf loses Cloudflare Access's variables with this one.
  def others_in_root = (others_on_main + pending_additions).uniq

  # The other access-control files in the root on main that no open change deletes.
  def others_on_main
    in_root(self.class.on_main.keys - pending_entries.reject(&:last).map(&:first))
  end

  # The access-control files an open change writes in the root that aren't on main: installs on its way.
  def pending_additions = in_root(pending_entries.select(&:last).map(&:first) - self.class.on_main.keys)

  # A retire that would take Cloudflare Access's variables out of the root while an open change adds an access-control
  # file there would leave that file without them: refused until that change is applied or rejected.
  def retire_refusal
    adding = retire_blocker or return nil
    "Change ##{adding.id} adds Cloudflare Access in #{instance.tenant_label}'s root, whose variables.tf retiring #{instance.name} rewrites: finish it first."
  end

  # That open change, or nil.
  def retire_blocker
    return nil unless installed? && others_on_main.empty? && pending_additions.any?

    ChangeRequest.pending.where(kind: WRITES).find { (self.class.entries(_1).map(&:first) & pending_additions).any? }
  end

  # What a retire deletes beside the instance's file (owner, 2026-12-17, as for Cloudflare Tunnel): its access-control
  # file, so the apply destroys its Access applications and policies with the instance, and the root's variables.tf
  # written without Cloudflare Access's variables when it was the root's last.
  def retire_files
    return [] unless installed?

    last = others_on_main.empty? # an addition on its way refuses the retire instead (retire_refusal)
    [ { "delete" => path }, *([ { "tenant_root" => { "tenant" => instance.tenant, "file" => "variables.tf", "bucket" => self.class.bucket, "access" => false } } ] if last) ]
  end

  def pending_entries = @pending_entries ||= ChangeRequest.pending.where(kind: WRITES + %w[retire]).flat_map { self.class.entries(_1) }

  def in_root(paths) = paths.uniq.select { File.dirname(_1) == Tenants::Roots.path(instance.tenant) } - [ path ]

  # Whether every hostname is gone from main and no change adds one: Remove is offered.
  def removable? = installed? && hosts.empty? && blocking_change.nil?
end
