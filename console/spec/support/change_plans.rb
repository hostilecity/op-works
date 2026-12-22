# Plans as terraform show -json gives them, with every setting the providers fill in by themselves (from their schemas at
# the versions the roots lock), for what a change's summary says of a real plan (CHANGE-PAGE, Runs::ChangeSummary).
module ChangePlans
  ZONE = "0123456789abcdef0123456789abcdef".freeze

  # A new VM as the plan has it: what modules/vm sets, the provider's defaults, and what only the apply will know.
  def new_vm(name, cpus: 2, memory: 4096, disk: 40, image: "/rails/storage/images/debian13-1.0.0.ova", volumes: [], **over)
    defaults = Runs::PlanSettings::DEFAULTS.fetch("vsphere_virtual_machine").reject { |key, _| key.include?("[]") }
    { **defaults, "name" => name, "num_cpus" => cpus, "memory" => memory, "guest_id" => "debian11_64Guest", "datacenter_id" => "dc", "resource_pool_id" => "pool", "datastore_id" => "ds",
      "host_system_id" => "host", "enable_disk_uuid" => volumes.any?, "folder" => nil, "tags" => nil, "clone" => [], "vapp" => [], "cdrom" => [], "nested_hv_enabled" => false, "boot_delay" => 0,
      "ovf_deploy" => [ { "local_ovf_path" => image, "disk_provisioning" => "thin", "allow_unverified_ssl_cert" => false, "enable_hidden_properties" => false, "remote_ovf_url" => nil } ],
      "extra_config" => { "guestinfo.metadata" => "bWV0YQ==", "guestinfo.metadata.encoding" => "base64", "guestinfo.userdata" => "c2VjcmV0", "guestinfo.userdata.encoding" => "base64" },
      "network_interface" => [ { **Runs::PlanSettings::CARD, "network_id" => "net-1", "use_static_mac" => true, "mac_address" => "00:50:56:00:00:01", "bandwidth_reservation" => 0, "ovf_mapping" => nil } ],
      "disk" => [ vm_disk("disk0", disk), *volumes.each_with_index.map { |path, i| vm_volume(path, i + 1) } ] }.merge(over.transform_keys(&:to_s))
  end

  NEW_VM_LATER = { "id" => true, "uuid" => true, "moid" => true, "default_ip_address" => true, "guest_ip_addresses" => true, "change_version" => true, "hardware_version" => true, "power_state" => true,
                   "disk" => [ { "uuid" => true, "key" => true, "device_address" => true, "path" => true, "datastore_id" => true, "storage_policy_id" => true } ],
                   "network_interface" => [ { "key" => true, "device_address" => true, "bandwidth_share_count" => true } ] }.freeze

  def vm_disk(label, size) = { **Runs::PlanSettings::DISK, "label" => label, "size" => size, "attach" => false, "unit_number" => 0, "io_share_count" => 1000, "write_through" => false }

  def vm_volume(path, unit, size: nil)
    { **Runs::PlanSettings::DISK, "label" => "volume-0#{unit}", "attach" => true, "path" => path, "datastore_id" => "ds", "unit_number" => unit, "io_share_count" => 1000, "size" => size }
  end

  # An instance as state has it.
  def old_vm(name, cpus: 2, memory: 4096, disk: 40, volumes: [], power: "on", ip: "192.0.2.10", **over)
    new_vm(name, cpus:, memory:, disk:, volumes:).merge("id" => "uuid-#{name}", "power_state" => power, "default_ip_address" => ip, "extra_config" => {}, "enable_disk_uuid" => volumes.any?)
                                                 .merge(over.transform_keys(&:to_s))
  end

  def volume_file(path, size) = { "size" => size, "vmdk_path" => path, "datastore" => "datastore1", "datacenter" => "dc-01", "type" => "thin", "adapter_type" => "lsiLogic", "create_directories" => true }

  def record(name, content: "192.0.2.10", type: "A", **over)
    { "name" => name, "type" => type, "content" => content, "value" => content, "ttl" => 3600, "zone_id" => ZONE, "proxied" => nil, "priority" => nil, "allow_overwrite" => false, "tags" => nil, "data" => [] }.merge(over.transform_keys(&:to_s))
  end

  def firewall_rule(source: "any", to: "any", port: "", protocol: "TCP", on: "opt5", action: "pass", description: "opw rule", **over)
    states = Runs::PlanSettings::STATES.each_with_object({}) { |key, held| key.split(".").then { |*path, last| path.reduce(held) { |at, part| at[part] ||= {} }[last] = -1 } }
    { "enabled" => true, "sequence" => 5000, "no_xmlrpc_sync" => false, "description" => description, "categories" => [], "interface" => { "interface" => Array(on), "invert" => false },
      "filter" => { "quick" => true, "action" => action, "direction" => "in", "ip_protocol" => "inet", "protocol" => protocol, "allow_options" => false, "icmp_type" => [], "log" => false, "schedule" => "",
                    "tcp_flags" => [], "tcp_flags_out_of" => [], "source" => { "net" => source, "port" => "", "invert" => false }, "destination" => { "net" => to, "port" => port, "invert" => false } },
      "stateful_firewall" => { **states, "type" => "keep", "policy" => "", "overload_table" => "", "no_pfsync" => false },
      "traffic_shaping" => { "shaper" => "", "reverse_shaper" => "" }, "source_routing" => { "gateway" => "", "disable_reply_to" => false, "reply_to" => "" },
      "priority" => { "match" => -1, "set" => -1, "low_delay_set" => -1, "match_tos" => "" }, "internal_tagging" => { "set_local" => "", "match_local" => "" } }.merge(over.transform_keys(&:to_s))
  end

  def port_forward(port:, target:, target_port:, **over)
    { "enabled" => true, "sequence" => 5000, "interface" => [ "wan" ], "ip_protocol" => "inet", "protocol" => "tcp", "source" => { "net" => "any", "port" => "", "invert" => false }, "log" => false,
      "destination" => { "net" => "wanip", "port" => port, "invert" => false }, "target" => { "ip" => target, "port" => target_port }, "nat_reflection" => "default", "description" => "opw forward" }.merge(over.transform_keys(&:to_s))
  end

  def firewall_alias(name, content, type: "host", **over)
    { "enabled" => true, "name" => name, "type" => type, "content" => Array(content), "interface" => "", "categories" => [], "update_freq" => -1, "path_expression" => "", "stats" => false, "description" => "opw" }.merge(over.transform_keys(&:to_s))
  end

  # One change of a plan. before and after default to what the actions say.
  def planned(address, actions, before: nil, after: nil, unknown: {}, sensitive: {}, importing: nil, deposed: nil, mode: "managed")
    type = address[/([a-z]+_[a-z_]+)\.[^.]+\z/, 1] || address.split(".")[-2]
    type = address.sub(/\["[^"]*"\]|\[\d+\]/, "").split(".")[-2] if address.include?("[")
    change = { "actions" => Array(actions), "before" => before, "after" => after, "after_unknown" => unknown, "before_sensitive" => sensitive, "after_sensitive" => sensitive }
    change["importing"] = importing if importing
    { "address" => address, "module_address" => address[/\Amodule\.[^.\[]+(?:\["[^"]+"\])?/], "mode" => mode, "type" => type, "name" => address.split(".").last[/\A[^\[]+/], "change" => change, "deposed" => deposed }.compact
  end

  # What modules/placement looks up: the host's own place, and its networks. "net-1" is the private network.
  LOOKUPS = { "vsphere_datacenter" => [ { "id" => "dc", "name" => "dc-01" } ], "vsphere_host" => [ { "id" => "host", "name" => "esxi-01", "resource_pool_id" => "pool" } ],
              "vsphere_datastore" => [ { "id" => "ds", "name" => "datastore1" } ],
              "vsphere_network" => [ { "id" => "net-1", "name" => "Private Network" }, { "id" => "net-public", "name" => "Public Network" }, { "id" => "net-ci", "name" => "t_ci" } ] }.freeze

  def self.lookups
    LOOKUPS.flat_map { |type, all| all.each_with_index.map { |values, i| { "address" => "module.placement.data.#{type}.n#{i}", "mode" => "data", "type" => type, "values" => values } } }
  end

  # The variables every root's plan takes.
  SETTINGS = { "cloudflare_account_id" => "acc", "access_otp_idp_id" => "otp" }.freeze

  # held: other resources state has, by address; the rest of the plan's own come from its changes.
  def plan_of(*changes, held: {}, variables: {}, outputs: {}, **extra)
    calls = changes.filter_map { _1["module_address"] if _1["type"] == "vsphere_virtual_machine" }.uniq.to_h { [ _1.delete_prefix("module."), { "source" => "../../modules/vm" } ] }
    zone = { "address" => "data.cloudflare_zone.this", "mode" => "data", "type" => "cloudflare_zone", "values" => { "id" => ZONE, "name" => "example.net" } }
    side = lambda do |key|
      own = changes.reject { _1["mode"] == "data" || _1["change"][key].nil? }.to_h { [ _1["address"], [ _1["type"], _1["change"][key] ] ] }
      all = held.to_h { |address, values| [ address, [ planned(address, "no-op")["type"], values ] ] }.merge(own)
      resources = all.map { |address, (type, values)| { "address" => address, "mode" => "managed", "type" => type, "name" => address.split(".").last, "values" => values } }
      root, inside = resources.partition { !_1["address"].start_with?("module.") }
      { "resources" => root + [ zone, *ChangePlans.lookups ], "child_modules" => inside.group_by { _1["address"][/\Amodule\.[^.\[]+(?:\["[^"]+"\])?/] }.map { |address, list| { "address" => address, "resources" => list } } }
    end
    Runs::TerraformPlan.new({ "format_version" => "1.2", "resource_changes" => changes, "output_changes" => outputs, "variables" => SETTINGS.merge(variables).transform_values { { "value" => _1 } },
                              "configuration" => { "root_module" => { "module_calls" => calls } }, "prior_state" => { "values" => { "root_module" => side.("before") } },
                              "planned_values" => { "root_module" => side.("after") } }.merge(extra.transform_keys(&:to_s)))
  end
end

RSpec.configure { |config| config.include ChangePlans }
