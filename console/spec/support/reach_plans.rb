# The network project's plans of the rules that a change brings (SERVICE-REACH), for its jobs' specs.
module ReachPlans
  include ChangePlans

  # The network project's plan of a change's rules, and anything else asked for: what modules/tenant_access makes of the very files that
  # the change writes, so no name, address or port here is the spec's own.
  def rules_plan(change, *other, only: change.reach_rules)
    made = change.file_operations.map(&:last).grep(Generated::TenantAccessFile).flat_map { |file| module_plan(file, only.map { _1["id"] }) }
    { "format_version" => "1.2", "resource_changes" => made + other, "configuration" => { "root_module" => {} }, "prior_state" => { "values" => { "root_module" => { "child_modules" => [] } } } }
  end

  def module_plan(file, ids)
    tenant, vms, rules, egress, openings = written(file.content).values_at("tenant", "vms", "rules", "egress", "openings")
    at = ->(address, after) { planned("module.access_tenant_#{tenant}.opnsense_firewall_#{address}", %w[create], after:, unknown: { "id" => true }) }
    rule = ->(key, **said) { TenantRail.by_key(key).then { |rail| firewall_rule(source: rail.alias_name, on: rail.interface_identifier, **said) } }
    outward = egress.select { ids.include?(_1["id"]) }.map { |e| at.(%(filter.egress["#{e['id']}"]), rule.(e["rail"] || tenant, to: e["alias"], port: e["ports"].tr(":", "-"), protocol: e["protocol"])) }
    ways = rules.flat_map { |from| from["targets"].map { [ "targets", from["source"], _1 ] } } + Array(openings).map { [ "openings", _1["rail"], _1 ] }
    inward = ways.select { |_, _, target| ids.include?(target["id"]) }.flat_map do |list, source, target|
      vm = vms.fetch(target["vm"])
      port = vm["ports"].fetch(target["port"])
      [ at.(%(filter.#{list}["#{target['id']}"]), rule.(source, to: vm["host_alias"], port: port["alias"], protocol: port["protocol"])), at.(%(alias.hosts["#{target['vm']}"]), firewall_alias(vm["host_alias"], vm["host"])),
        at.(%(alias.ports["#{target['vm']}/#{target['port']}"]), firewall_alias(port["alias"], port["ports"], type: "port")) ]
    end
    (outward + inward).uniq { _1["address"] }
  end

  # A generated file's values, read back from its text.
  def written(content)
    lines = content.lines.reject { _1.start_with?("#", "module ", "}") || _1.match?(/^  (?:source|tenants|interfaces|wan_interface) /) }
    json = lines.join.gsub(/("[^"]*"|\b[a-z_]+) += /) { "#{_1[/"[^"]*"/] || _1[/\w+/].to_json}: " }.gsub(/([}\]"])\n(?=\s*")/, "\\1,\n").gsub(/,(?=\s*[}\]])/, "")
    JSON.parse("{#{json}}")
  end
end
