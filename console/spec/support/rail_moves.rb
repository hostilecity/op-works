# A tenant with three rails, web-1 on its protected one, and the plans of its move to another (RAILS-MOVE), as terraform show gives them.
module RailMoves
  FILE = Generated::TenantAccessFile

  def rail_move_values(name = "web-1", rail: "protected")
    { "name" => name, "network" => "tenant", "rail" => rail, "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => "/rails/storage/images/debian12.ova", "mac_address" => "00:50:56:01:02:03" }
  end

  # web-1's https is open from public, db-1's postgres from protected, and platform reaches web-1's https.
  def rail_move_tenant!
    shop = railed_tenant!("shop", "public", "protected", "private", interfaces: { "public" => "opt31", "protected" => "opt32", "private" => "opt33" })
    { web: [ "web-1", "protected", "10.27.192.2", "https", "443" ], db: [ "db-1", "private", "10.29.192.2", "postgres", "5432" ] }.each_value do |name, posture, ipv4, port, ports|
      vm = on_rail!(shop, name, posture, ipv4:, file_values: rail_move_values(name, rail: posture))
      PortExposure.create!(instance: vm, name: port, ports: [ ports ], protocol: "TCP")
    end
    rules_on_main!(shop, vms: { "web-1" => { "host" => "web-1.example.net", "rail" => "shop/protected", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } },
                                "db-1" => { "host" => "db-1.example.net", "rail" => "shop/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } },
                         openings: [ { "id" => "o000001", "from" => "shop/public", "vm" => "web-1", "port" => "https" }, { "id" => "o000002", "from" => "shop/protected", "vm" => "db-1", "port" => "postgres" } ])
    shop
  end

  def rail_change(address, actions, before: nil, after: nil, unknown: {})
    { "address" => address, "mode" => "managed", "type" => address[/\.((?:opnsense|vsphere|cloudflare)_[a-z_]+)\./, 1], "change" => { "actions" => actions, "before" => before, "after" => after, "after_unknown" => unknown } }
  end

  def rail_plan(*changes, resources: [], groups: {})
    held = ->(side) { changes.filter_map { |change| (values = change["change"][side] || (change["change"]["before"] if change["change"]["actions"] == %w[no-op])) && change.slice("address", "mode", "type").merge("values" => values) } }
    looked = groups.map { |id, name| { "address" => "data.vsphere_network.#{id}", "mode" => "data", "type" => "vsphere_network", "values" => { "id" => id, "name" => name } } }
    { "format_version" => "1.2", "resource_changes" => changes, "configuration" => { "root_module" => {} }, "planned_values" => { "root_module" => { "resources" => held.("after") + resources } },
      "prior_state" => { "values" => { "root_module" => { "resources" => held.("before") + resources + looked } } } }
  end

  def rule_values(from:, on:, to:, port:)
    { "sequence" => 5000, "enabled" => true, "description" => "opw", "interface" => { "interface" => [ on ], "invert" => false },
      "filter" => { "quick" => true, "action" => "pass", "direction" => "in", "protocol" => "TCP", "source" => { "net" => from, "port" => "", "invert" => false }, "destination" => { "net" => to, "port" => port, "invert" => false } } }
  end

  # An opening made or taken away, with the aliases that go with it.
  def opening_changes(id, rail, *actions)
    alias_of = ->(name, type, content) { { "name" => name, "type" => type, "content" => [ content ], "enabled" => true, "description" => "opw" } }
    { %(opnsense_firewall_filter.openings["#{id}"]) => rule_values(from: rail.alias_name, on: rail.interface_identifier, to: FILE.host_alias("web-1"), port: FILE.port_alias("web-1", "https")),
      'opnsense_firewall_alias.hosts["web-1"]' => alias_of.(FILE.host_alias("web-1"), "host", "web-1.example.net"),
      'opnsense_firewall_alias.ports["web-1/https"]' => alias_of.(FILE.port_alias("web-1", "https"), "port", "443") }.map do |address, values|
      rail_change("module.access_tenant_shop.#{address}", actions, **(actions == %w[create] ? { after: values, unknown: { "id" => true } } : { before: values }))
    end
  end

  # web-1's card onto another port group; ttl: how long its record lives.
  def card_plan(to: "private", ttl: 300, sized: 2, extra: [])
    before = { "name" => "web-1", "num_cpus" => 2, "default_ip_address" => "10.27.192.2", "network_interface" => [ { "network_id" => "net-protected", "adapter_type" => "vmxnet3", "mac_address" => "00:50:56:01:02:03" } ] }
    after = before.except("default_ip_address").merge("num_cpus" => sized, "network_interface" => [ before["network_interface"].first.merge("network_id" => "net-#{to}") ])
    record = { "address" => "module.web-1.cloudflare_record.this[0]", "mode" => "managed", "type" => "cloudflare_record", "values" => { "hostname" => "web-1.example.net", "content" => "10.27.192.2", "ttl" => ttl } }
    rail_plan(rail_change("module.web-1.vsphere_virtual_machine.this", %w[update], before:, after:, unknown: { "default_ip_address" => true }), *extra, resources: [ record ],
              groups: %w[public protected private].to_h { [ "net-#{_1}", "t_shop_#{_1}" ] })
  end

  def record_plan(content: "10.29.192.3", **more)
    before = { "hostname" => "web-1.example.net", "content" => "10.27.192.2", "ttl" => 300 }
    rail_plan(rail_change("module.web-1.cloudflare_record.this[0]", %w[update], before:, after: before.merge("content" => content, **more.stringify_keys)))
  end
end

RSpec.configure { |config| config.include RailMoves }
