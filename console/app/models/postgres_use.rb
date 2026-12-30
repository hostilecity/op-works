# Who uses an instance's PostgreSQL (POSTGRES-LISTEN; mockups listen-*.html): apps on its own instance alone, or on others too.
# One change of its services file (ServiceCatalog::USED_BY), which restarts it, with what lets others reach it: its port is exposed
# in the same change, and opened to the rail in front, if there is one (RailOpenings). Taken back, the port's opening goes first,
# then the port. A port that is exposed already is used as it is, and only one of PostgreSQL's port alone is closed.
#
# At an install, and in a request, it is chosen with the rest (installing:, Asked), and its rules join those of what the service must reach.
#
# Once it is merged it can only be finished: main has the setting, so the next play of any services change would open or close the port
# (ChangeRequest#merged_reject_refusal). One that opens it and can't be finished, as the rails in front changed since, is ended by
# taking it back, which takes its place (ending). Not a request's: until its instance is there, nothing plays.
#
# With the change (ChangeReach): { "use" => OTHERS or OWN (none for a request), "rules" => its openings, "closes" => true when they go,
# "port" => { "operation" => "expose" or "remove", "instance" (none for one that the change makes), "vm", "name", "ports", "protocol",
# "front" => the rail in front } }.
class PostgresUse
  include ActiveModel::Model

  ROLE, INPUT = ServiceCatalog::USED_BY
  OTHERS = ServiceCatalog::OTHERS
  OWN = "own".freeze
  PORT = "5432".freeze
  NAME = "postgres".freeze
  EXPOSED_SINCE = "its port was exposed since this was planned".freeze
  STOP_FIRST = "Apps on other instances use it. Change who uses it first.".freeze

  attr_reader :instance

  validate :possible
  validate :fits, if: -> { errors.none? }

  # An instance that a request makes: what an opening says of it (RailOpenings#opening).
  Asked = Data.define(:name, :dns_name)

  # to: OTHERS, or anything else for its own instance's apps alone. installing: the ServicesRequest that installs it.
  def initialize(instance:, to: nil, installing: nil)
    @instance = instance
    @to = to
    @installing = installing
  end

  # What a form has chosen until something else is (owner, 2026-12-28): on a private rail a database is there for the apps in front.
  def self.default(tenant, rail) = (OTHERS if rail&.posture == "private" && tenant && !tenant.legacy? && RailOpenings.new(tenant).front_of(rail))

  # What was typed for it in a form's inputs, or nil.
  def self.typed(inputs) = inputs.to_h[ROLE].then { _1[INPUT].to_s if _1.respond_to?(:key?) && _1.key?(INPUT) }

  # The same as change_parts for an instance that a request makes, once nothing refuses it: ArgumentError with why its rules can't be
  # written. parts: the request's own rules.
  def self.asked_parts(tenant:, rail:, name:, host:, parts:)
    front = RailOpenings.new(tenant).front_of(rail)
    spec = { "name" => NAME, "ports" => [ PORT ], "protocol" => "TCP" }
    port = { "operation" => "expose", "vm" => name, **spec, "front" => front&.key }.compact
    file, rules = front ? opened(tenant, front, rail, Asked.new(name:, dns_name: host), spec, parts.first) : [ nil, [] ]
    joined(parts, file, { "rules" => rules, "port" => port })
  end

  # stale, for a request: only the rails can have changed.
  def self.asked_stale(change)
    port = change.reach.to_h["port"] or return
    tenant = Tenant.by_key(change.root)
    "the rails of #{tenant.name} changed since this was planned" unless RailOpenings.new(tenant).front_of(tenant.rail_for(change.rail))&.key == port["front"]
  end

  # The port of an instance that a request made is exposed, once the instance has its record.
  def self.made!(instance, change)
    port = change&.reach.to_h["port"] or return
    ExposeRequest.exposure_applied!(change, port.merge("instance" => instance.id))
  end

  # The tenant's rules file with the opening, and the opening as a rule of the change. files: that change's, whose own is written on.
  def self.opened(tenant, front, rail, instance, spec, files)
    own = files.find { _1.dig("tenant_access", "tenant") == tenant.key }
    file = TenantAccessRequest.new(tenant:).opening([ RailOpenings.new(tenant).opening(front, rail, instance, PortExposure.new(**spec)) ], onto: own&.dig("tenant_access", "state"))
    made = file["tenant_access"]["state"]["openings"].select { _1.values_at("from", "vm", "port") == [ front.key, instance.name, spec["name"] ] }
    [ file, made.map { rule_of(_1, tenant, spec) } ]
  end

  def self.rule_of(opening, tenant, spec) = { "id" => opening["id"], "opening" => true, "tenant" => tenant.key, "from" => opening["from"], "to" => opening["vm"], "vm" => opening["vm"], "port" => opening["port"], **spec.slice("ports", "protocol") }

  # A change's own rules and this one's, as one.
  def self.joined((files, reach), file, own)
    files = files.reject { file && _1.dig("tenant_access", "tenant") == file.dig("tenant_access", "tenant") }
    all = own.merge("rules" => reach.to_h["rules"].to_a + own["rules"])
    [ [ *files, file ].compact, all ]
  end
  private_class_method :opened, :joined, :asked_stale

  def others? = @to == OTHERS

  # Whether they do now, as main has it.
  def self.others?(services) = services[ROLE].to_h[INPUT] == OTHERS

  def now? = self.class.others?(main)

  # Whether playing main's services, as they are, may open or close its port: they say other than what was last applied, by a change that
  # isn't finished or an edit by hand. Where nothing is known of what was applied (it was imported, or moved from another tenant), it is
  # taken to be its own instance's alone, the default, so only an opening is said.
  def self.unsaid?(tenant, name, services)
    others = others?(services)
    instance = Instance.current.find_by(tenant:, name:) or return others
    last = applied(instance)
    others?(last ? services_of(last) : {}) != others || changes_of(instance).where(kind: "services", state: %w[failed superseded], apply_run_id: (last&.apply_run_id.to_i + 1)..).where.not(merge_sha: nil).any? { _1.use && (_1.use == OTHERS) != others }
  end

  # The last change that applied its services, by when that ran: one that checks main as it is merges nothing, and a request's are
  # installed after it. None of an earlier instance's of its name.
  def self.applied(instance)
    installed = ->(change) { change.services_file && change.after_runs.exists?(job_type: "service_install", state: "succeeded") }
    changes_of(instance).where(state: "applied").order(Arel.sql("apply_run_id DESC NULLS LAST"), id: :desc).find { _1.kind == "services" || installed.(_1) }
  end

  def self.changes_of(instance)
    made = ChangeRequest.through_renames(instance) { |was| Generated::Writer.path_for(instance.tenant, was) }
    retired = made.where(kind: "retire", state: "applied").maximum(:id).to_i
    ChangeRequest.through_renames(instance) { |was| Generated::ServicesFile.path_for(instance.tenant, was) }.where(kind: "services").or(made.where(kind: "request")).where(id: (retired + 1)..)
  end

  # Its openings that ended because main no longer had them.
  def self.changes_ended(instance) = changes_of(instance).where(kind: "services", state: "superseded", superseded_by_id: nil).where.not(merge_sha: nil).where("change_requests.reach->>'use' = ?", OTHERS).order(id: :desc)

  def self.services_of(change) = (change.services_file || change.files.first["services"]).fetch("services").to_h

  private_class_method :applied, :changes_of, :services_of

  # The open change of who uses it, or nil: until it is done, neither of the two is so.
  def changing = request.open_change&.then { _1 if _1.use }

  # The rails that an opening on main lets in to its port.
  def reached_from = openings.map { _1["from"] }.uniq

  # Whether it can be chosen here at all: never on the console's own instance, nor on a legacy tenant's, whose network isn't the
  # console's to open or close.
  def offered? = tenant.present? && !MoveRequest.console_vm?(instance)

  def refusal = request.refusal || (port_request.refusal unless ending) || (preparing_refusal || left_open if others?)

  # The merged change that opens the port and isn't finished, whose place taking it back takes; or nil.
  def ending = others? ? nil : changing&.then { _1 if _1.use_to_take_back? }

  def pending_change = request.pending_change

  # The other tenants' rules that use its port, which has to stay for them.
  def rules = others? ? [] : covering.flat_map { port_request.rules_using(_1.name) }.uniq { _1["id"] }

  def tenant = port_request.tenant

  def rail = port_request.rail

  def front = port_request.front

  def submit!(actor:)
    return nil unless valid?

    request.errors.clear
    change = request.submit!(actor:, title: self.class.title(others?, instance), port: self)
    request.errors.each { errors.add(:base, _1.message) } unless change
    change
  rescue ArgumentError => e # its rules, under the lock
    errors.add(:base, "#{e.message.upcase_first}.") if errors.none?
    nil
  end

  def self.title(others, instance) = "#{others ? 'Let' : 'Stop'} other instances #{others ? 'use' : 'using'} PostgreSQL on #{instance.name} in #{instance.tenant_label}"

  # What choosing others opens, for its choice in a form.
  def opens = self.class.opens(tenant:, front:, name: instance.name)

  def self.opens(tenant:, front:, name:)
    return "Opens port #{PORT} to #{rail_words(front.key).delete_suffix(' rail')} instances, and to #{name}'s own rail." if front

    "Opens port #{PORT} to #{tenant.several_rails? ? "#{name}'s own rail" : "the other instances in #{tenant.name}"}."
  end

  def self.covers?(port) = port.protocol.split("/").include?("TCP") && port.ports.any? { |range| Range.new(*range.split(":").map(&:to_i).minmax).cover?(PORT.to_i) }

  # A rail by its key, in words: "payments' protected rail".
  def self.rail_words(key)
    tenant = Tenants::Roots.label(TenantRail.tenant_of(key))
    "#{tenant}#{tenant.end_with?('s') ? "'" : "'s"} #{TenantRail.by_key(key)&.posture || key.split('/').last} rail"
  end

  # The files and the record of it, under the lock: [[a rules file], reach]. ArgumentError with why not. parts: the same of what is
  # installed with it.
  def change_parts(parts = [ [], nil ])
    reset_checks
    raise ArgumentError, errors.full_messages.first.delete_suffix(".") unless valid?

    file, rules = others? ? opening(parts.first) : closing
    port = { "operation" => others? ? "expose" : "remove", "instance" => instance.id, "vm" => instance.name, **spec, "front" => front&.key }.compact if others? || closes_port?
    self.class.send(:joined, parts, file, { "use" => others? ? OTHERS : OWN, "rules" => rules, "closes" => (true if rules.any? && !others?), "port" => port }.compact)
  end

  # Why what a change lists isn't what it would do now, or nil: the rails in front changed, or another tenant uses the port.
  def self.stale(change)
    return asked_stale(change) unless change.use

    instance = Instance.current.find_by(tenant: change.root, name: change.instance_name) or return "#{change.instance_name} is gone"
    use = new(instance:, to: change.use)
    return "the rails of #{use.tenant&.name || 'its tenant'} changed since this was planned" if use.others? && use.front&.key != change.reach.dig("port", "front")

    return "#{TenantAccessRequest.source_label(use.rules.first)}'s rule uses its port" if use.rules.any?

    EXPOSED_SINCE if !use.others? && change.reach["port"].nil? && use.closes_port?
  end

  # What an opening that ended leaves open (ChangeReach#end_off_main!), and where to close it; or nil.
  def self.stays(change) = still_open(change)&.then { "#{_1}: stop exposing it on its Overview." }

  def self.still_open(change)
    port = change.reach["port"] if change.use == OTHERS
    return unless port && Instance.current.find_by(id: port["instance"])&.port_exposures&.exists?(name: port["name"])

    ports, open = port["ports"].map { _1.tr(":", "-") }.join(", "), (change.use_openings.first if change.reach_opened?)
    "#{open ? "#{rail_words(open['from']).upcase_first} can still reach #{port['vm']} on" : "#{port['vm']} still exposes"} #{ports}"
  end

  # Whether taking it back closes a port that is exposed.
  def closes_port? = exposure.present? && closes?

  private

  def main = request.current

  def request
    @request ||= @installing || ServicesRequest.new(instance:).then do |request|
      had = request.current
      next request unless had.key?(ROLE)

      ServicesRequest.new(instance:, services: had.merge(ROLE => others? ? had[ROLE].merge(INPUT => OTHERS) : had[ROLE].except(INPUT))).tap { |one| one.takes_back = !others? }
    end
  end

  def port_request = (@port_request ||= ExposeRequest.new(instance:, operation: others? ? "expose" : "remove", params: spec.merge("ports" => PORT)))

  # The exposed ports that PostgreSQL's is one of, whatever their names. The one of it alone first.
  def covering = (@covering ||= instance.port_exposures.order(:id).select { self.class.covers?(_1) }.sort_by { alone?(_1) ? 0 : 1 })

  def exposure = covering.first

  # Of PostgreSQL's port and no other: one of more isn't this change's to close.
  def alone?(port) = port.ports == [ PORT ] && port.protocol == "TCP"

  def closes? = exposure.nil? || alone?(exposure)

  def spec = { "name" => exposure&.name || NAME, "ports" => exposure&.ports || [ PORT ], "protocol" => exposure&.protocol || "TCP" }

  # Its openings on main: the rail in front reaches it already.
  def openings = tenant ? Array(ChangeRequest.tenant_access_state(tenant.key).to_h["openings"]).select { _1.values_at("vm", "port") == [ instance.name, spec["name"] ] } : []

  def opening(files)
    return [ nil, [] ] if front.nil? || openings.any? { _1["from"] == front.key }

    self.class.send(:opened, tenant, front, rail, instance, spec, files)
  end

  def closing
    gone = closes? ? openings : []
    gone.any? ? [ TenantAccessRequest.new(tenant:).closing(gone.pluck("id")), gone.map { self.class.rule_of(_1, tenant, spec) } ] : [ nil, [] ]
  end

  # An opening that was changed back on GitHub, whose port is open as it left it: main may have no rule for it, and one more change would
  # say that others can connect without making any. Not a port that was exposed since.
  def left_open
    ended = self.class.changes_ended(instance).find { |change| instance.port_exposures.where(created_at: ..change.updated_at).exists?(name: change.reach.dig("port", "name")) } or return
    "#{self.class.still_open(ended)}. Stop exposing it first."
  end

  def preparing_refusal = ("#{instance.name} has no DNS record yet: choose this once it has one." if instance.dns_name.blank?)

  def possible
    return errors.add(:base, "PostgreSQL isn't on #{instance.name}.") unless main.key?(ROLE) || @installing
    return errors.add(:base, "Only apps on #{instance.name} can use its PostgreSQL.") unless offered?

    reason = refusal
    errors.add(:base, reason) if reason
  end

  def fits
    if others?
      return errors.add(:base, "Its application user is PostgreSQL's superuser, which can't connect from other instances.") if request.services[ROLE].to_h["app_user"] == "postgres"

      errors.add(:base, "#{instance.name} exposes something else as #{NAME}. Give that another name first.") if exposure.nil? && instance.port_exposures.exists?(name: NAME)
    else
      using = rules
      errors.add(:base, "#{using.map { "#{TenantAccessRequest.source_label(_1)}'s rule" }.to_sentence.upcase_first} #{using.one? ? 'uses' : 'use'} its port. Remove it there first.") if using.any?
    end
  end

  def reset_checks = %i[@request @port_request @covering].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
end
