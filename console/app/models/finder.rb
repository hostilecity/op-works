# What the top bar's search finds (FIND-ANYTHING, FR-S.6; owner, 2026-12-26): instances, tenants, disks, changes, addresses
# and settings, by a part of a name, a hostname or an address. Each is a page the operator could open from its own list,
# where every operator sees the same; nothing removed is found, and no text but names, addresses and titles is looked at.
# Not runs: the owner wasn't asked about those. In the same few queries whatever there is.
class Finder
  # A kind shows this many: more to type narrows it further than more to read.
  SHOWN = 5
  SHORTEST = 2
  LONGEST = 100

  Setting = Data.define(:name, :line, :route, :argument, :also) do
    def initialize(name:, route:, line: nil, argument: nil, also: nil) = super
  end

  attr_reader :text

  def initialize(text) = @text = text.is_a?(String) ? text.delete("\0").squish.first(LONGEST) : ""

  def asked? = text.length >= SHORTEST

  # { kind => what was found }, the best first, without the kinds that have none.
  def groups = @groups ||= asked? ? { instances:, tenants:, disks:, changes:, settings: }.compact_blank : {}

  # The public hostname or DNS name an instance was found by, when its name or address isn't what was typed; or nil.
  def hostname_of(instance)
    return if holds?(instance.name) || holds?(instance.ipv4)

    [ instance.dns_name, *hostnames[[ instance.tenant, instance.name ]] ].compact.select { holds?(_1) }.min_by { rank(_1) }
  end

  # A change's number as it may be typed, 12 or #12, or nil.
  def number = text[/\A#?(\d{1,9})\z/, 1]

  private

  def like = @like ||= "%#{ActiveRecord::Base.sanitize_sql_like(text)}%"

  def holds?(value) = value.to_s.downcase.include?(text.downcase)

  # The whole of it, then what starts with it, then the rest.
  def rank(value) = value.to_s.downcase.then { |it| [ it == text.downcase ? 0 : it.start_with?(text.downcase) ? 1 : 2, it ] }

  def best(found, by: :name) = found.sort_by { rank(_1.public_send(by)) }.first(SHOWN)

  def instances
    @instances ||= begin
      found = Instance.current.where("name ILIKE :like OR dns_name ILIKE :like OR ipv4 ILIKE :like", like:)
      hostnames.keys.group_by(&:first).each { |tenant, led| found = found.or(Instance.current.where(tenant:, name: led.map(&:last))) }
      whole, rest = found.to_a.partition { address && _1.ipv4 == text }
      (whole + rest.sort_by { rank(_1.name) }).first(SHOWN)
    end
  end

  # { [ tenant, instance ] => its public hostnames that hold the text }: from its services on main, and only those inputs
  # that are hostnames.
  def hostnames
    @hostnames ||= InstanceService.where(state: "generated").where("services::text ILIKE ?", like).each_with_object({}) do |row, found|
      HostnameUse.targets(row).each { |hostname, name| (found[[ row.tenant, name ]] ||= []) << hostname if holds?(hostname) }
    end
  end

  # A tenant by its network too: one of its addresses that no instance has leads to it.
  def tenants
    all = Tenant.current.to_a
    found = all.select { holds?(_1.name) || (!_1.legacy? && _1.all_rails.any? { |rail| holds?(rail.cidr) }) }
    found = all.select { !_1.legacy? && _1.all_rails.any? { |rail| IPAddr.new(rail.cidr).include?(address) } } if found.empty? && address && instances.empty?
    best(found)
  end

  # The text as a whole IPv4 address, or nil.
  def address
    return @address if defined?(@address)

    @address = (IPAddr.new(text) if text.match?(/\A\d{1,3}(\.\d{1,3}){3}\z/))
  rescue IPAddr::Error
    @address = nil
  end

  # An instance's system disk and volumes by its name, and a volume by its own.
  def disks
    system = best(Instance.current.where("name ILIKE ?", like))
    volumes = Volume.current.where("name ILIKE :like OR instance_name ILIKE :like", like:).sort_by { [ rank(_1.name), _1.instance_name.to_s ] }
    named, on_named = volumes.partition { holds?(_1.name) }
    (named + system + on_named).first(SHOWN)
  end

  # By number, or by the names its title and its file have. Newest first.
  def changes
    found = ChangeRequest.where("title ILIKE :like OR target_path ILIKE :file OR renamed_from ILIKE :like", like:, file: "%/instance\\_#{like.delete_prefix('%').delete_suffix('%')}%")
    found = found.or(ChangeRequest.where(id: number)) if number
    found = found.or(ChangeRequest.where(id: as_shown.select(:id))) if verb
    ChangePage.for(found.order(Arel.sql(ChangeRequest.sanitize_sql_array([ "id = ? DESC, id DESC", number.to_i ]))).limit(SHOWN).to_a)
  end

  # What the text's first word asks for when it is one that titles have, in any of its forms, or nil: a change is stored as
  # "Resize web-1" and shown as "Resized web-1".
  def verb = @verb ||= plain(text.split.first)

  def plain(word) = Wording::FORMS.find { |plain, forms| [ plain, *forms ].include?(word.upcase_first) }&.first

  # Shown with that word, where the title doesn't begin with it.
  SHOWN_AS = { "Create" => "request", "Change" => "services", "Undo" => "revert" }.freeze

  # The changes whose title begins with it and that have every other word typed, in the title, the file or the kind.
  def as_shown
    begun = ChangeRequest.where("title ILIKE ?", "#{verb} %").or(ChangeRequest.where(kind: SHOWN_AS[verb]))
    text.split.drop(1).reduce(begun) do |found, word|
      found.where("concat_ws(' ', title, target_path, kind) ILIKE ?", "%#{ActiveRecord::Base.sanitize_sql_like(plain(word) || word)}%")
    end
  end

  # Every page of Settings, and the owner's account.
  SETTINGS = [
    *Integrations::Catalog::PROVIDERS.map { Setting.new(name: _1.label, line: _1.purpose, route: :edit_integration_path, argument: _1.key) },
    Setting.new(name: "Integrations", route: :integrations_path),
    Setting.new(name: "Sizes and capacity", line: "The host's totals and the sizes a request offers", route: :sizes_path, also: "host totals"),
    Setting.new(name: "Service secrets", route: :service_secrets_path),
    Setting.new(name: "SSH keys", line: "Who can sign in to the instances", route: :ssh_keys_path, also: "deploy keys laptop key"),
    Setting.new(name: "Your account", line: "Time zone, authenticator and recovery codes", route: :account_path, also: "time zone second factor authenticator recovery codes")
  ].freeze

  def settings = best(SETTINGS.select { holds?(_1.name) || holds?(_1.also) })
end
