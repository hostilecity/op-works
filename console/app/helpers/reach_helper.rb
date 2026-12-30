# What a form's services must reach out of their tenant (SERVICE-REACH; shared/_reach), and what a change lets it reach.
module ReachHelper
  # Which choices need a row, for reach_controller.js: the service, its own input's value, whether the install can do without it, and why.
  def reach_needs(reach, row)
    row.needs.map { |role, destination| { service: role, when: destination.conditions, optional: destination.optional, why: destination.why_for(reach.family) } }.to_json
  end

  # "443", "7844 tcp, udp". A rule to an instance opens every port of what it exposes.
  def reach_port(row) = row.target ? reach_ports(*row.target.values_at("ports", "protocol")) : reach_ports([ row.port ], row.protocol)

  def reach_ports(ports, protocol) = [ ports.map { _1.tr(":", "-") }.join(", "), (protocol.downcase.split("/").join(", ") unless protocol == "TCP") ].compact.join(" ")

  # What each tenant may reach by a change's rules, and which other tenants let it in: [[label, words, small]].
  # Not a port of PostgreSQL's, which the change's own rows have (PostgresUse).
  def reach_lines(change)
    outward, inward = (change.reach_rules - change.use_openings).partition { _1["alias"] }
    lines = outward.group_by { _1["tenant"] }.map do |tenant, rules|
      by_port = rules.group_by { reach_ports([ _1["ports"] ], _1["protocol"]) }
      small = by_port.map { |port, some| safe_join([ "on #{port}: ", safe_join(some.map { tag.code(_1["alias"]) }, ", ") ]) }
      [ "#{Tenants::Roots.label(tenant)} may reach", reach_names(rules), safe_join([ "For every instance in #{Tenants::Roots.label(tenant)}, ", safe_join(small, "; ") ]) ]
    end
    lines + inward.map do |rule|
      from, into = TenantRail.label(rule["from"]), Tenants::Roots.label(rule["tenant"])
      every = "every instance in #{from}, on "
      [ "#{into} takes traffic", "From #{from}, to #{rule['vm']}", safe_join([ rule["to"] == rule["vm"] ? "From #{every}" : "For #{rule['to']}, from #{every}", tag.code(reach_ports(rule["ports"], rule["protocol"])) ]) ]
    end
  end

  # "Docker Hub, its downloads and Google storage".
  def reach_names(rules)
    names = rules.map { _1["to"] }.uniq
    names.each_with_index.map { |name, i| i.positive? && name == "#{names[i - 1]}'s downloads" ? "its downloads" : name }.to_sentence(last_word_connector: " and ")
  end

  # Where a host that something in the tenant can't reach is allowed: Add outbound rule on its Network tab, with the alias and the port
  # filled in where the catalog has the host and OPNsense the alias.
  def reach_allow_path(tenant, host)
    known = ServiceReach.rule_for(tenant, host.to_s)
    tenant_access_url(tenant, drawer: "outbound", **(known ? { tenant_access_request: known } : {}))
  end

  # After its rules were applied, whatever became of the rest: "payments may reach Docker Hub now. That stays."
  # An app's sign-in first (ONLINE-ONE-CHANGE): "Its sign-in is in place, and payments takes traffic from platform now. That stays."
  def reach_stays(change)
    opened = change.use_openings
    outward, inward = (change.reach_rules - opened).partition { _1["alias"] }
    said = outward.group_by { _1["tenant"] }.map { |tenant, rules| "#{Tenants::Roots.label(tenant)} may reach #{reach_names(rules)} now." }
    said += inward.map { "#{Tenants::Roots.label(_1['tenant'])} takes traffic from #{TenantRail.label(_1['from'])} now." }
    said += opened.map { "#{PostgresUse.rail_words(_1['from']).upcase_first} #{change.closes_reach? ? "can't" : 'can'} reach #{_1['vm']} on #{reach_ports(_1['ports'], _1['protocol'])}#{change.closes_reach? ? ' any more' : ' now'}." }
    said = [] unless change.reach_opened?
    said[0] = [ "Its sign-in is in place", said.first ].compact.join(", and ").then { said.any? ? _1 : "#{_1}." } if change.signed_in?
    "#{said.join(' ')} That stays."
  end
end
