# What moving an instance to another rail closes, keeps and opens, in words (RAILS-MOVE; mockup rails-move.html), for its dialog and
# its approval alike. Of the rules on main: what is on a rail is the rail's, so the instance takes the new one's and leaves the old
# one's.
class RailMoveEffects
  def initialize(instance:, tenant:, from:, to:, state:, opening:, reach:)
    @instance = instance
    @name = instance.name
    @tenant = tenant
    @from = from
    @to = to
    @state = state
    @opening = opening
    @reach = reach
  end

  # Ports in words, with the protocol unless it is what is meant anyway.
  def self.numbers(ports, protocol) = "#{Array(ports).map { _1.tr(":", "-") }.join(", ")}#{" #{protocol}" unless protocol == "TCP"}"

  def to_h
    lost, won = reached(@from), reached(@to)
    { "closes" => [ *(lost - won).map { "#{@name} can't reach #{_1} any more." }, *fronts(left).map { |front, ports| "#{front} can't reach #{@name} on #{ports} any more." },
                    ("#{@from.label} can't reach #{@name} any more." if beside(@from).any?), ("It can't open websites any more, only what a rule allows." if web?(@from) && !web?(@to)) ].compact,
      "keeps" => inbound.map { |source, ports| "#{source.upcase_first} still reaches it on #{ports}." },
      "opens" => [ "Everything on #{@to.label} reaches all its ports.", *fronts(@opening).map { |front, ports| "#{front} reaches #{@name} on #{ports}." }, *(won - lost).map { "#{@name} can reach #{_1}." },
                   ("It can open any website." if web?(@to) && !web?(@from)), *@reach.map { |row| "#{@to.label} can reach #{row.to} on #{self.class.numbers([ row.port ], row.protocol)}, which its services need." } ].compact }
  end

  private

  def web?(rail) = AccessPosture.web_egress?(rail.posture)

  def beside(rail) = @tenant.held_by.fetch(rail.posture, []) - [ @name ]

  def left = Array(@state["openings"]).select { _1["vm"] == @name }

  # What a rail's instances reach by rule: what is behind it, aliases outside, and other tenants' instances.
  def reached(rail)
    behind = Array(@state["openings"]).select { _1["from"] == rail.key && _1["vm"] != @name }.map { "#{_1["vm"]} on #{numbers(@state, _1)}" }
    outside = Array(@state["egress"]).select { _1["rail"] == (rail.key if rail.long_key?) }.map { "#{_1["alias"]} on #{self.class.numbers([ _1["ports"] ], _1["protocol"])}" }
    others = ChangeRequest.tenant_access_states_on_main.except(@tenant.key).flat_map do |key, state|
      state["rules"].select { _1["from"] == "tenant" && _1["source"] == rail.key }.flat_map { |rule| rule["targets"].map { "#{_1["vm"]} in #{key} on #{numbers(state, _1)}" } }
    end
    behind + outside + others
  end

  # The rail in front, with the ports it reaches.
  def fronts(openings) = openings.group_by { _1["from"] }.to_h { |key, list| [ @tenant.posture_of(key).capitalize, list.map { |one| numbers_of(one["port"]) }.join(", ") ] }

  # Who else reaches it, by rule: that stays with it.
  def inbound
    @state["rules"].filter_map { |rule| (mine = rule["targets"].select { _1["vm"] == @name }).any? ? [ TenantAccessRequest.source_label(rule), mine.map { numbers(@state, _1) }.join(", ") ] : nil }
  end

  def numbers(state, target) = self.class.numbers(*state.dig("vms", target["vm"], "ports", target["port"]).to_h.values_at("ports", "protocol"))

  def numbers_of(port) = @instance.port_exposures.find_by(name: port)&.then { self.class.numbers(_1.ports, _1.protocol) } || numbers(@state, { "vm" => @name, "port" => port })
end
