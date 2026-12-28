# What a change of a tenant's rules closes, and what becomes of what is connected through it (RAILS-CREATE, ADR 0026 section 5).
# OPNsense keeps an open connection after its rule is gone. Whether the console can end it depends on what the OPNsense key
# may do, which the worker finds out before the change waits for approval, so that the approval says what will happen. Kept
# with the change (change_requests.closing):
#
#   { "pairs" => [{ "from" => the network it is closed to, or nil for anyone, "vm", "address", "ports", "protocol" }],
#     "lasts" => whether something it closes can't be ended (an outbound rule, or an end whose address isn't known here),
#     "clears" => whether the key can end the rest, "done" => true once it did, or false when it couldn't }
class RailClosing
  # What the change takes away from the rules on main, or nil when it closes nothing. Before its merge only: main is it after.
  def self.of(change)
    return unless change.kind == "access"

    pairs, lasts = [], false
    change.tenant_access_entries.each do |key, after|
      before = ChangeRequest.tenant_access_state(key).to_h
      left = opened(after.to_h).map(&:first)
      opened(before).reject { |rule, _| left.include?(rule) }.each do |rule, from|
        found = pair(before, rule, from)
        # An end that isn't known is never taken for anyone: what is open to it lasts.
        found["address"] && (from || rule.first == "internet") ? pairs << found : lasts = true
      end
      lasts ||= (ids(before["egress"]) - ids(after.to_h["egress"])).any?
    end
    { "pairs" => pairs, "lasts" => lasts } if pairs.any? || lasts
  end

  def self.ids(rules) = Array(rules).map { _1["id"] }

  # Each way in: what identifies it, and where from.
  def self.opened(state)
    rules = Array(state["rules"]).flat_map { |rule| rule["targets"].map { |target| [ [ rule["from"], rule["source"], target["vm"], target["port"] ], network(rule) ] } }
    rules + Array(state["openings"]).map { |opening| [ [ "opening", opening["from"], opening["vm"], opening["port"] ], TenantRail.by_key(opening["from"])&.cidr ] }
  end

  def self.network(rule)
    case rule["from"]
    when "tenant" then TenantRail.by_key(rule["source"])&.cidr
    when "network" then Tenants.legacy_subnet(rule["source"])
    when "instance" then Instance.current.find_by(name: rule["source"])&.ipv4
    end
  end

  def self.pair(state, rule, from)
    _, _, vm, port = rule
    { "from" => from, "vm" => vm, "address" => Instance.where(name: vm).order(:removed_at).last&.ipv4, **state.dig("vms", vm, "ports", port).to_h.slice("ports", "protocol") }
  end
  private_class_method :ids, :opened, :network, :pair

  attr_reader :change

  def initialize(change) = @change = change

  def closing = change.closing.to_h

  def any? = closing.any?

  # What the change's page says of open connections, or nil: what will happen, and once it is applied, only what didn't.
  def words
    return unless any?
    return ("Connections that were open may still be open. OPNsense didn't end them." if closing["done"] == false) if change.applied?
    return "Connections that are open stay open until they end." if closing["lasts"] || !closing["clears"]

    "Connections that are open are ended too."
  end
end
