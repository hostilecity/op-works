# What a change of a tenant's rules closes, and what becomes of what is connected through it (RAILS-CREATE, ADR 0026 section 5).
# OPNsense keeps an open connection after its rule is gone. Whether the console can end it depends on what the OPNsense key
# may do, which the worker finds out before the change waits for approval, so that the approval says what will happen. Kept
# with the change (change_requests.closing):
#
#   { "pairs" => [{ "from" => the network it is closed to, or nil for anyone, "except" => what other rules still let in to
#                   those ports: [{ "net", "ports", "protocol" }], "vm", "address", "ports", "protocol" }],
#     "lasts" => whether something it closes can't be ended (an outbound rule, or an end whose address isn't known here),
#     "some" => true when that is so of a port it closes, not only of an outbound rule's,
#     "clears" => whether the key can end the rest, "done" => true once it did, or false when it couldn't }
class RailClosing
  # What the change takes away from the rules on main, or nil when it closes nothing. Before its merge only: main is it after.
  def self.of(change)
    return unless change.kind == "access"

    pairs, lasts, some = [], false, false
    change.tenant_access_entries.each do |key, after|
      before = ChangeRequest.tenant_access_state(key).to_h
      kept = opened(after.to_h)
      left = kept.map(&:first)
      opened(before).reject { |rule, _| left.include?(rule) }.each do |rule, from|
        found = pair(before, rule, from)
        still = still_let_in(kept, after.to_h, found)
        # An end that isn't known is never taken for anyone: what is open to it lasts. Nor is one that another rule still lets in.
        found["address"] && (from || rule.first == "internet") && still.all? { _1["net"] } ? pairs << found.merge(still.any? ? { "except" => still } : {}) : lasts = some = true
      end
      lasts ||= (ids(before["egress"]) - ids(after.to_h["egress"])).any?
    end
    { "pairs" => pairs, "lasts" => lasts, **(some ? { "some" => true } : {}) } if pairs.any? || lasts
  end

  def self.ids(rules) = Array(rules).map { _1["id"] }

  # Each way in: what identifies it, and where from.
  def self.opened(state)
    rules = Array(state["rules"]).flat_map { |rule| rule["targets"].map { |target| [ [ rule["from"], rule["source"], target["vm"], target["port"] ], network(rule) ] } }
    rules + Array(state["openings"]).map { |opening| [ [ "opening", opening["from"], opening["vm"], opening["port"] ], TenantRail.by_key(opening["from"])&.cidr ] }
  end

  MANAGEMENT = { "ports" => [ "22" ], "protocol" => "TCP" }.freeze

  # What still lets in to a closed port's numbers, whatever the port is called, each from its network on its own ports: the rules
  # that stay, and the management networks on 22. The network is nil for one that isn't known here.
  def self.still_let_in(kept, after, closed)
    rules = kept.filter_map { |(kind, _, vm, port), from| { "net" => from, **after.dig("vms", vm, "ports", port).to_h.slice("ports", "protocol") } if vm == closed["vm"] && kind != "internet" }
    management = NetworkSetting.latest&.management&.values&.pluck("net") || [ nil ]
    (rules + management.map { { "net" => _1, **MANAGEMENT } }).select { meets?(_1, closed) }.uniq
  end

  def self.meets?(one, other)
    ranges = [ one, other ].map { |all| Array(all["ports"]).map { Range.new(*_1.split(":").map(&:to_i).minmax) } }
    ranges.first.product(ranges.last).any? { |a, b| a.overlap?(b) } && [ one, other ].map { _1["protocol"].to_s.split("/") }.reduce(:&).any?
  end

  def self.network(rule)
    case rule["from"]
    when "tenant" then TenantRail.by_key(rule["source"])&.cidr
    when "network" then (Tenants.legacy_subnet(rule["source"]) unless VpnNetwork.source?(rule))
    when "instance" then Instance.current.find_by(name: rule["source"])&.ipv4
    end
  end

  def self.pair(state, rule, from)
    _, _, vm, port = rule
    { "from" => from, "vm" => vm, "address" => Instance.where(name: vm).order(:removed_at).last&.ipv4, **state.dig("vms", vm, "ports", port).to_h.slice("ports", "protocol") }
  end
  private_class_method :ids, :opened, :still_let_in, :meets?, :network, :pair

  attr_reader :change

  def initialize(change) = @change = change

  def closing = change.closing.to_h

  def any? = closing.any?

  # What the change's page says of open connections, or nil: what will happen, and once it is applied, only what didn't.
  def words
    return unless any?
    return ("Connections that were open may still be open. OPNsense didn't end them." if closing["done"] == false) if change.applied?
    return "Connections that are open stay open until they end." unless closing["clears"]
    return "Some connections that are open stay open until they end." if closing["some"]
    return "Connections to a closed port are ended too. Others stay open until they end." if closing["lasts"]

    "Connections that are open are ended too."
  end
end
