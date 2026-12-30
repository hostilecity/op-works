# Put an app online in one change (ONLINE-ONE-CHANGE, FR-6.8, FR-6.9; mockups online-*.html), from the instance it runs on: its hostname
# on a Cloudflare Tunnel, that there is or that the change installs, the sign-in in front of it, and what has to be allowed for the
# tunnel to reach it. One services change of the tunnel's instance (ChangeOnline), by the code and the checks of each of its parts: Add
# route (TunnelRoute), Install (ServicesRequest), Protect a hostname (AccessControlRequest) and SERVICE-REACH (OnlineReach).
class OnlineRequest
  include ActiveModel::Model

  # A tunnel to choose. key: how the form names it. new: whether the change installs it.
  Tunnel = Data.define(:key, :instance, :name, :new)

  FIRST_LIST = "owner-only".freeze
  NEW_LIST = "/new".freeze # what allow is for a list that this makes: no list can have the name
  SIGN_INS = %w[email none].freeze

  attr_reader :instance, :label, :port, :scheme, :allow, :session, :list_name, :email, :reach_form, :tunnel

  validate :can_start
  validate :tunnel_chosen, if: -> { errors.none? }
  validate :sign_in_chosen, if: -> { errors.none? }
  validate :route_fits, if: -> { errors.none? }
  validate :sign_in_fits, if: -> { errors.none? }

  # params: hostname (the name before the zone), zone, port, scheme, tunnel (its key), sign_in (email or none), allow (a list's name, or
  # NEW_LIST), list_name and email for a new list, session, and reach, what was ticked of what isn't allowed yet.
  def initialize(instance:, params: {})
    @instance = instance
    params = params.to_h.deep_stringify_keys
    @label = params["hostname"].to_s.strip.downcase
    @zone = params["zone"].to_s.strip.downcase.presence
    @port = params.fetch("port", "443").to_s.strip
    @scheme = params["scheme"].presence_in(ServiceCatalog::SCHEMES) || "https"
    @tunnel = params["tunnel"].present? ? tunnels.find { _1.key == params["tunnel"] } : tunnels.first
    @sign_in = params["sign_in"].presence
    @allow = params["allow"].presence || lists.first&.name || NEW_LIST
    @list_name = params["list_name"].to_s.strip.downcase.presence || (FIRST_LIST if lists.empty?)
    @email = params["email"].to_s.strip.presence
    @session = params["session"].presence || Generated::AccessControlFile::DEFAULT_SESSION
    @reach_form = params["reach"]
  end

  # The tunnels it may go through: those that may reach it, the one on its own instance first, then its tenant's, then others', and
  # after them a new one.
  def tunnels = (@tunnels ||= there + added)

  # The zones its tunnel serves, as Add route offers them.
  def zones = tunnel ? route.zones : []

  def zone = @zone || zones.first

  # Its zones' hostnames that go through another tunnel now, as Add route says them.
  def elsewhere = tunnel ? route.elsewhere : {}

  def lists = (@lists ||= AccessAllowList.includes(:members).order(:name).select { _1.members.any? })

  def hostname = tunnel ? route.hostname : ""

  # By email unless it can't be: then None is chosen by hand.
  def sign_in = @sign_in || ("email" unless sign_in_refusal)

  def by_email? = sign_in == "email"

  # Why it can't sign in by email here, or nil.
  def sign_in_refusal = (@sign_in_refusal ||= [ access_request.refusal ]).first

  # Why the instance can't go online now, or nil: what is said in the button's place.
  def refusal
    return "#{instance.name} isn't created yet." unless instance.in_git && instance.in_state
    return Integrations::Cloudflare.tunnel_refusal if Integrations::Cloudflare.tunnel_refusal
    return "Change ##{open_change.id} puts #{instance.name} online: finish it first." if open_change

    return if tunnels.any?

    entry ? "A tunnel needs a Debian instance." : "Main's services aren't known yet: refresh first."
  end

  # The change that is putting it online now, or nil.
  def open_change = (@open_change ||= [ ChangeRequest.putting_online(instance).order(:id).last ]).first

  # Why a new tunnel isn't offered on the app's own instance, or nil.
  def new_elsewhere
    return if added.empty? || added.any? { _1.instance == instance } || entry.family_refusal(instance.family).nil?

    "A tunnel needs Debian, and #{instance.name} runs #{ImageFamilies[instance.family]&.label || 'another system'}."
  end

  # What its tunnel can't reach yet (shared/_reach).
  def reach = routed.reach

  # The change, or nil with errors. A list that it makes is saved with it, both or neither.
  def submit!(actor:)
    return nil unless valid?

    change = routed.submit!(actor:, title: "Put #{hostname} online".first(120))
    routed.errors.each { errors.add(:base, _1.message) } unless change
    change
  end

  # For the services change it is in (ServicesRequest).
  def reach_for(request)
    services = tunnel.new ? request.services.except(*request.current.keys) : {}
    OnlineReach.new(tunnel_on: tunnel.instance, app: instance, app_port: port, hostname: (hostname if label.present?), catalog: request.catalog, services:, form: reach_form)
  end

  # The sign-in's files, looked at once more under the request's lock, and the list it makes.
  def sign_in_parts(actor)
    return [] unless by_email?

    asked = access_request
    unless asked.valid?
      asked.errors.each { errors.add(:base, _1.message) }
      raise ActiveRecord::Rollback
    end
    asked.make_list!(actor) if asked.makes_list?
    asked.files
  end

  # What the change says of itself (ChangeOnline).
  def facts(reach)
    { "tenant" => instance.tenant, "instance" => instance.name, "hostname" => hostname, "port" => port.to_i, "scheme" => scheme, "new_tunnel" => tunnel.new,
      "sign_in" => ({ "allow" => allow == NEW_LIST ? list_name : allow, "session" => session } if by_email?), "exposes" => reach.exposes }.compact
  end

  private

  def there
    rows = InstanceService.where(state: "generated").where("jsonb_exists(services, ?)", ServiceCatalog::TUNNEL).index_by { [ _1.tenant, _1.name ] }
    on = Instance.current.where(in_git: true, in_state: true, name: rows.keys.map(&:last)).select { rows.key?([ _1.tenant, _1.name ]) && reaches?(_1) }
    on.sort_by { [ if _1 == instance then 0 elsif _1.tenant == instance.tenant then 1 else 2 end, _1.tenant, _1.name ] }
      .map { Tunnel.new(key: "#{_1.tenant}/#{_1.name}", instance: _1, name: rows[[ _1.tenant, _1.name ]].services.dig(ServiceCatalog::TUNNEL, "tunnel_name"), new: false) }
  end

  # Where a new one could go in its tenant: the instances whose system takes it, that have none and may reach the app. On the public
  # rail, where that has one: a tunnel is what brings the internet in (ADR 0026). Else on the app's own first.
  def added
    return @added if @added
    return @added = [] unless entry

    taken = InstanceService.where(tenant: instance.tenant).where("state = 'edited' OR jsonb_exists(services, ?)", ServiceCatalog::TUNNEL).pluck(:name)
    on = Instance.current.where(in_git: true, in_state: true, tenant: instance.tenant).where.not(name: taken).select { reaches?(_1) && entry.family_refusal(_1.family).nil? }
    on = on.select { rail_of(_1).posture == "public" }.presence || on if Tenant.by_key(instance.tenant)&.several_rails?
    @added = on.sort_by { [ _1 == instance ? 0 : 1, _1.name ] }.map { Tunnel.new(key: "new/#{_1.name}", instance: _1, name: new_name(_1), new: true) }
  end

  # Its tenant's name, or its instance's where a tunnel has that already.
  def new_name(on)
    @names ||= InstanceService.where("jsonb_exists(services, ?)", ServiceCatalog::TUNNEL).map { _1.services.dig(ServiceCatalog::TUNNEL, "tunnel_name") }
    name = Tenants::Roots.name_of(on.tenant)
    @names.include?(name) ? on.name : name
  end

  def entry
    @entry ||= StoredCatalog.catalog&.entries&.dig(ServiceCatalog::TUNNEL)
  rescue ServiceCatalog::Invalid
    nil
  end

  def rail_of(on) = Tenant.by_key(on.tenant)&.rail_of(on)

  # With a legacy tenant, whose rules aren't the console's, only inside it.
  def reaches?(on)
    return on.tenant == instance.tenant if on == instance || [ on, instance ].any? { Tenants::Roots.legacy?(_1.tenant) }

    OnlineReach.may_reach?(rail_of(on), rail_of(instance))
  end

  def route
    @route ||= TunnelRoute.new(instance: tunnel.instance, operation: "add", install: (install if tunnel.new), params: { "hostname" => label, "zone" => @zone, "vm" => instance.name, "port" => port, "scheme" => scheme })
  end

  def install = ServicesRequest.install(instance: tunnel.instance, service: ServiceCatalog::TUNNEL, inputs: { ServiceCatalog::TUNNEL => { "tunnel_name" => tunnel.name } })

  # Its services change, with the route in it.
  def routed = @routed ||= route.with_route.tap { _1.online = self }

  def access_request
    list = allow == NEW_LIST ? { list_name:, email: } : { allow: }
    AccessControlRequest.new(instance:, operation: "put_online", hostname:, session:, **list)
  end

  def can_start = refusal && errors.add(:base, refusal)

  def tunnel_chosen = tunnel || errors.add(:base, "Choose a tunnel that can reach #{instance.name}.")

  def sign_in_chosen
    return errors.add(:base, "Choose how people sign in.") unless SIGN_INS.include?(sign_in)
    return unless by_email?

    errors.add(:base, sign_in_refusal) if sign_in_refusal
    errors.add(:base, "Name the new allow list.") if allow == NEW_LIST && list_name.nil?
  end

  # Add route's checks, with those of the services change it is.
  def route_fits
    routed
    route.errors.each { errors.add(_1.attribute, _1.message) } unless route.valid?
    return unless errors.none? && tunnel.new && route.elsewhere[hostname]

    errors.add(:hostname, "goes through another tunnel now, and only a tunnel that is there can take it over")
  end

  def sign_in_fits
    return unless by_email?

    asked = access_request
    asked.errors.each { errors.add(:base, _1.message) } unless asked.valid?
  end
end
