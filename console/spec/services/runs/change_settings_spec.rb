require "rails_helper"

# The guard on what a change's page leaves out (CHANGE-PAGE; review of #371): each resource a summary describes, with
# every setting its provider has changed in turn, or set to an odd value on a new one. Either the page's own words show
# the value, before and after, or the action is listed whole and "Nothing else changes" is gone. The only others are
# EXCEPTIONS, each with its reason; one that no longer happens fails too, so the list stays short.
RSpec.describe Runs::ChangeSummary, "every setting of what it describes" do
  # The settings each type has beside those ChangePlans' plans hold, from the providers' schemas at PlanSettings::VERSIONS:
  # path => a value for one that is set.
  OTHERS = {
    "vsphere_virtual_machine" => {
      %w[annotation] => "odd", %w[alternate_guest_name] => "odd", %w[boot_retry_enabled] => true, %w[cpu_hot_add_enabled] => true, %w[cpu_hot_remove_enabled] => true, %w[cpu_performance_counters_enabled] => true,
      %w[cpu_reservation] => 77, %w[cpu_share_count] => 77, %w[custom_attributes a] => "odd", %w[datastore_cluster_id] => "odd", %w[efi_secure_boot_enabled] => true, %w[enable_logging] => true,
      %w[ept_rvi_mode] => "odd", %w[hv_mode] => "odd", %w[ignored_guest_ips] => [ "odd" ], %w[memory_hot_add_enabled] => true, %w[memory_reservation] => 77, %w[memory_reservation_locked_to_max] => true,
      %w[memory_share_count] => 77, %w[nvme_controller_count] => 7, %w[pci_device_id] => [ "odd" ], %w[replace_trigger] => "odd", %w[run_tools_scripts_before_guest_reboot] => true, %w[sata_controller_count] => 7,
      %w[storage_policy_id] => "odd", %w[sync_time_with_host_periodically] => true, %w[vbs_enabled] => true, %w[vtpm] => [ { "version" => "odd" } ], %w[vvtd_enabled] => true, %w[wait_for_guest_ip_timeout] => 77,
      %w[extra_config guestinfo.other] => "odd", %w[a_setting_added_later] => "odd", [ "disk", 0, "eagerly_scrub" ] => true, [ "disk", 0, "io_reservation" ] => 77, [ "disk", 0, "keep_on_remove" ] => true,
      [ "network_interface", 0, "physical_function" ] => "odd", [ "ovf_deploy", 0, "deployment_option" ] => "odd", [ "ovf_deploy", 0, "ip_protocol" ] => "odd", [ "ovf_deploy", 0, "ovf_network_map", "a" ] => "odd"
    },
    "vsphere_host_port_group" => {
      %w[allow_mac_changes] => true, %w[allow_forged_transmits] => true, %w[standby_nics] => [ "odd" ], %w[teaming_policy] => "odd", %w[check_beacon] => true, %w[failback] => true, %w[notify_switches] => true,
      %w[shaping_enabled] => true, %w[shaping_average_bandwidth] => 77, %w[shaping_burst_size] => 77, %w[shaping_peak_bandwidth] => 77
    },
    "cloudflare_record" => { %w[comment] => "odd" },
    "cloudflare_zero_trust_access_application" => {
      %w[zone_id] => "odd", %w[destinations] => [ { "type" => "public", "uri" => "odd" } ], %w[self_hosted_domains] => [ "odd" ], %w[cors_headers] => [ { "allow_all_origins" => true } ], %w[saas_app] => [ { "app_url" => "odd" } ],
      %w[target_criteria] => [ { "port" => 77 } ], %w[enable_binding_cookie] => true, %w[custom_deny_message] => "odd", %w[custom_deny_url] => "odd", %w[custom_non_identity_deny_url] => "odd",
      %w[http_only_cookie_attribute] => true, %w[same_site_cookie_attribute] => "none", %w[logo_url] => "odd", %w[service_auth_401_redirect] => true, %w[custom_pages] => [ "odd" ], %w[tags] => [ "odd" ],
      %w[app_launcher_logo_url] => "odd", %w[header_bg_color] => "odd", %w[bg_color] => "odd", %w[footer_links] => [ { "url" => "odd" } ], %w[landing_page_design] => [ { "title" => "odd" } ],
      %w[skip_app_launcher_login_page] => true, %w[allow_authenticate_via_warp] => true, %w[options_preflight_bypass] => true, %w[scim_config] => [ { "enabled" => true } ]
    },
    "cloudflare_zero_trust_access_policy" => {
      %w[application_id] => "odd", %w[zone_id] => "odd", %w[precedence] => 7, %w[exclude] => [ { "email" => [ "odd" ] } ], %w[isolation_required] => true, %w[purpose_justification_required] => true,
      %w[purpose_justification_prompt] => "odd", %w[approval_required] => true, %w[approval_group] => [ { "approvals_needed" => 7 } ], %w[session_duration] => "odd", %w[connection_rules] => [ { "ssh" => [ { "usernames" => [ "odd" ] } ] } ],
      [ "include", 0, "email_domain" ] => [ "odd" ], [ "include", 0, "group" ] => [ "odd" ], [ "include", 0, "any_valid_service_token" ] => true, [ "include", 0, "geo" ] => [ "odd" ], [ "include", 1 ] => { "ip" => [ "odd" ] }
    },
    "opnsense_firewall_alias" => { %w[ip_protocol] => [ "IPv6" ] },
    "opnsense_kea_subnet" => {
      %w[static_routes] => [ { "destination_ip" => "odd", "router_ip" => "odd" } ], %w[domain_name] => "odd", %w[domain_search] => [ "odd" ], %w[time_servers] => [ "odd" ], %w[next_server] => "odd",
      %w[tftp_server] => "odd", %w[tftp_bootfile] => "odd"
    }
  }.freeze

  FIRST_BOOT_DATA = "the first boot's data: it holds keys, so neither its value nor a change of it is ever shown; the approved commit makes it".freeze
  FIREWALL_LABEL = "a rule is read from what it holds, never from its description; one that isn't the console's own is listed (below)".freeze
  # "scenario: setting" => why the page needn't say it, or list it.
  EXCEPTIONS = {
    **[ "a new instance", "an instance created again", "an instance rebuilt" ].to_h { [ "#{_1}: disk[].label", "a disk's label is only what the provider knows it by" ] },
    **%w[metadata metadata.encoding userdata userdata.encoding].flat_map { |key| [ "a new instance: extra_config.guestinfo.#{key}", "an instance created again: extra_config.guestinfo.#{key}", "an instance rebuilt: extra_config.guestinfo.#{key}" ] }.to_h { [ _1, FIRST_BOOT_DATA ] },
    "a new instance: disk[].unit_number" => "which SCSI slot a volume is in: a guest finds it by its own ID",
    "an instance created again: disk[].unit_number" => "which SCSI slot a volume is in: a guest finds it by its own ID",
    "an instance given a volume: disk[].unit_number" => "which SCSI slot a volume is in: a guest finds it by its own ID",
    "an instance given a volume: disk[].label" => "a disk's label is only what the provider knows it by",
    "a new allow policy: include[].email" => "the addresses are hidden by the plan, and never repeated: the console shows its own list",
    "an allow list's save: include[].email" => "the same; the page shows the console's addresses beside this summary",
    "an allow policy changed: include[].email" => "the same; its row says that they change",
    "a new tunnel: secret" => "a secret is never shown, nor that it differs",
    **%w[datastore datacenter type adapter_type create_directories].to_h { [ "a volume deleted: #{_1}", "goes with the volume, whose row says that it is deleted" ] },
    "a rebuild's marker: input" => "a number that only tells Terraform to rebuild, which the instance's own rows say"
  }.freeze

  let(:operator) { create(:operator) }

  before do
    new_tenant!("ci", posture: "protected", interface_identifier: "opt9", root_written: true)
    new_tenant!("shop", posture: "protected", interface_identifier: "opt7", root_written: true)
  end

  def change(kind, name: "web-1", root: "legacy/fleet", files: [ { "write" => { "name" => name } } ], path: "tf-config/projects/fleet/instance_#{name}.tf", **rest)
    ChangeRequest.new(kind:, root:, files:, target_path: path, title: "A change", **rest)
  end

  def vm(name = "web-1") = "module.#{name}.vsphere_virtual_machine.this"

  def in_access(type, name, key = nil) = "module.access_control_web-1.cloudflare_zero_trust_access_#{type}.#{name}[#{key ? key.to_json : 0}]"

  def app(host) = { "account_id" => "acc", "name" => host, "domain" => host, "type" => "self_hosted", "session_duration" => "24h", "allowed_idps" => [ "otp" ], "auto_redirect_to_identity" => true, "app_launcher_visible" => true, "policies" => [ "p-office" ], "skip_interstitial" => false }

  def policy(name, decision, **include) = { "id" => "p-#{name}", "account_id" => "acc", "name" => "op-works: #{name}", "decision" => decision, "include" => [ include.transform_keys(&:to_s) ], "require" => [] }

  let(:volume) { "volumes/web-1/data.vmdk" }
  let(:held_volume) { { "vsphere_virtual_disk.web-1_data" => volume_file(volume, 20) } }
  let(:access) { change("access", name: "tenant_shop", root: "network", path: "tf-config/projects/network/access_tenant_shop.tf", files: [ { "tenant_access" => { "tenant" => "shop" } } ]) }
  let(:network) { { "wan_interface" => "wan", "network_interfaces" => { "protected" => "lan", "vpn" => "opt12" }, "tenants" => { "shop" => { "interface" => "opt7" }, "ci" => { "interface" => "opt9" } } } }
  let(:aliases) do
    { 'module.tenant["shop"].opnsense_firewall_alias.net[0]' => firewall_alias("opw_t_shop", "198.51.100.0/28", type: "network"), 'module.access_tenant_shop.opnsense_firewall_alias.hosts["web-1"]' => firewall_alias("opw_web", "web-1-vm.example.net") }
  end
  let(:control) do
    file = { "access_control" => { "tenant" => "ci", "name" => "web-1", "hostnames" => [ { "hostname" => "app.example.net", "allow" => "office", "session" => "24h", "bypass" => [] } ] } }
    change("access_control", root: "ci", files: [ file ], path: "tf-config/tenants/ci/access_control_web-1.tf")
  end
  let(:policies) { { in_access("policy", "allow", "office") => policy("office", "allow", email: [ "jane@example.com" ]), in_access("policy", "bypass") => policy("bypass", "bypass", everyone: true) } }
  let(:renaming) do
    rules = { "tenant" => "shop", "vms" => { "shop-1" => { "ports" => { "https" => {} } } }, "rules" => [ { "targets" => [ { "id" => "t1", "vm" => "shop-1" } ] } ] }
    change("rename", name: "shop-1", root: "shop", path: "tf-config/tenants/shop/instance_shop-1.tf", files: [ { "write" => { "name" => "shop-1" } }, { "tenant_access" => { "tenant" => "shop", "state" => rules } } ], renamed_from: "web-1",
                     rename_facts: { "dns" => %w[web-1-vm.example.net shop-1-vm.example.net], "hostnames" => [], "tunnels" => [] })
  end
  let(:tunnel) { "module.tunnel_web-1" }
  let(:services) { change("services", files: [ { "services" => { "name" => "web-1" } }, { "tunnel" => { "account_id" => "acc" } } ], path: "tf-config/projects/fleet/instance_web-1.services.yml") }
  let(:new_app) { planned(in_access("application", "host", "app.example.net"), "create", after: app("app.example.net")) }
  let(:new_bypass) { planned(in_access("application", "bypass", "app.example.net/up"), "create", after: app("app.example.net/up").merge("policies" => [ "p-bypass" ], "auto_redirect_to_identity" => false, "allowed_idps" => nil)) }
  let(:rule) { firewall_rule(source: "opw_t_shop", to: "opw_web", port: "443", on: "opt7") }
  let(:vpn_rule) { firewall_rule(source: "opt12", to: "opw_web", port: "443", on: "opt12").tap { _1["source_routing"]["disable_reply_to"] = true } }
  let(:route) { record("app.example.net", type: "CNAME", content: "t-1.cfargotunnel.com", ttl: 1, proxied: true) }
  let(:its_tunnel) { { "#{tunnel}.cloudflare_zero_trust_tunnel_cloudflared.this" => { "id" => "t-1", "name" => "lab" } } }
  let(:tenant) { change("tenant", name: "tenants", root: "network", path: "tf-config/generated/tenants.tfvars", files: [ { "tenants" => { "tenant" => "shop", "step" => "create", "entries" => [] } } ]) }

  # The change, the plan's action (address, actions, before, after, unknown, sensitive, importing), and what else its plan has.
  def scenario(name)
    case name
    when "a new instance" then [ change("request"), [ vm, "create", nil, new_vm("web-1", volumes: [ volume ]), ChangePlans::NEW_VM_LATER ], { held: held_volume } ]
    when "a new address" then [ change("request"), [ "module.web-1.cloudflare_record.this[0]", "create", nil, record("web-1-vm") ], {} ]
    when "a new volume" then [ change("volume_add"), [ "vsphere_virtual_disk.web-1_data", "create", nil, volume_file(volume, 20) ], {} ]
    when "an instance resized" then [ change("resize"), [ vm, "update", old_vm("web-1", volumes: [ volume ]), old_vm("web-1", volumes: [ volume ]) ], { held: held_volume } ]
    when "an instance given a volume"
      [ change("volume_attach"), [ vm, "update", old_vm("web-1"), old_vm("web-1", volumes: [ volume ]) ], { held: held_volume } ]
    when "an instance rebuilt"
      [ change("rebuild"), [ vm, %w[delete create], old_vm("web-1", volumes: [ volume ]), new_vm("web-1", volumes: [ volume ], image: "/rails/storage/images/debian13-1.1.0.ova"), ChangePlans::NEW_VM_LATER ], { held: held_volume } ]
    when "an instance created again" then [ change("rebuild"), [ vm, "create", nil, new_vm("web-1", volumes: [ volume ]), ChangePlans::NEW_VM_LATER ], { held: held_volume } ]
    when "a rebuild's marker" then [ change("rebuild"), [ "module.web-1.terraform_data.rebuild", "update", { "input" => "1", "triggers_replace" => nil }, { "input" => "1", "triggers_replace" => nil } ], {} ]
    when "an instance moved" then [ change("move", root: "ci", source_root: "legacy/fleet"), [ vm, "update", old_vm("web-1"), old_vm("web-1") ], {} ]
    when "an instance's address moved with it" # an import reads back none of content, value and allow_overwrite (change #53)
      unread = record("web-1-vm").merge("content" => nil, "value" => nil, "allow_overwrite" => nil)
      own = planned(vm, "no-op", before: old_vm("web-1"), after: old_vm("web-1"), importing: { "id" => "/dc-01/vm/web-1" })
      [ change("move", root: "ci", source_root: "legacy/fleet"), [ "module.web-1.cloudflare_record.this[0]", "update", unread, record("web-1-vm"), {}, {}, { "id" => "zone/record" } ], { with: [ own ] } ]
    when "an instance renamed" then [ renaming, [ vm("shop-1"), "update", old_vm("web-1"), old_vm("web-1").merge("name" => "shop-1") ], {} ]
    when "its DNS name with it" then [ renaming, [ "module.shop-1.cloudflare_record.this[0]", %w[delete create], record("web-1-vm"), record("shop-1-vm").except("value"), { "id" => true, "hostname" => true, "value" => true } ], {} ]
    when "a rule on it with it"
      file = Generated::TenantAccessFile
      was, now = %w[web-1 shop-1].map { firewall_rule(to: file.host_alias(_1), port: file.port_alias(_1, "https")) }
      [ renaming, [ 'module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]', "update", was, now ], { on: "network" } ]
    when "an alias of it with it"
      was, now = %w[web-1 shop-1].map { firewall_alias(Generated::TenantAccessFile.host_alias(_1), "#{_1}-vm.example.net") }
      [ renaming, [ 'module.access_tenant_shop.opnsense_firewall_alias.hosts["shop-1"]', "update", was, now ], { on: "network" } ]
    when "an address read again" then [ change("resize"), [ "module.web-1.cloudflare_record.this[0]", "update", record("web-1-vm"), record("web-1-vm") ], {} ]
    when "a volume grown" then [ change("volume_grow", volume_path: volume), [ "vsphere_virtual_disk.web-1_data", "update", volume_file(volume, 20), volume_file(volume, 20) ], {} ]
    when "a volume deleted" then [ change("volume_delete", volume_path: volume), [ "vsphere_virtual_disk.web-1_data", "delete", volume_file(volume, 20), nil ], {} ]
    when "a volume detached for its deletion"
      [ change("volume_delete", volume_path: volume), [ vm, "update", old_vm("web-1", volumes: [ volume ]), old_vm("web-1", volumes: [ volume ]).merge("disk" => [ vm_disk("disk0", 40) ]) ],
        { with: [ planned("vsphere_virtual_disk.web-1_data", "delete", before: volume_file(volume, 20)) ] } ]
    when "a new hostname" then [ control, [ in_access("application", "host", "app.example.net"), "create", nil, app("app.example.net") ], { held: policies } ]
    when "a hostname changed" then [ control, [ in_access("application", "host", "app.example.net"), "update", app("app.example.net"), app("app.example.net") ], { held: policies } ]
    when "a path that skips sign-in" then [ control, [ in_access("application", "bypass", "app.example.net/up"), "create", nil, new_bypass["change"]["after"] ], { held: policies } ]
    when "a new allow policy" then [ control, [ in_access("policy", "allow", "office"), "create", nil, policies.values.first, {}, { "include" => [ { "email" => true } ] } ], { with: [ new_app ] } ]
    when "a new bypass policy" then [ control, [ in_access("policy", "bypass"), "create", nil, policies.values.last ], { with: [ new_bypass ] } ]
    when "an allow policy changed", "an allow list's save"
      save = change("access_list", root: "ci", files: [ { "access_list" => { "name" => "office", "addresses" => [ "sam@example.com" ], "roots" => [ "ci" ] } } ], path: "access_list/office")
      [ name == "an allow list's save" ? save : control, [ in_access("policy", "allow", "office"), "update", policies.values.first, policies.values.first, {}, { "include" => [ { "email" => true } ] } ], {} ]
    when "a new tunnel" then [ services, [ "#{tunnel}.cloudflare_zero_trust_tunnel_cloudflared.this", "create", nil, { "account_id" => "acc", "name" => "lab", "secret" => "x", "config_src" => "local" }, { "id" => true, "cname" => true, "tunnel_token" => true }, { "secret" => true } ], {} ]
    when "a tunnel's secret"
      [ services, [ "#{tunnel}.random_bytes.secret", "create", nil, { "length" => 32, "keepers" => nil }, { "base64" => true } ], { with: [ planned("#{tunnel}.cloudflare_zero_trust_tunnel_cloudflared.this", "create", after: { "name" => "lab" }) ] } ]
    when "a new route" then [ services, [ %(#{tunnel}.cloudflare_record.route["app.example.net"]), "create", nil, route ], { held: its_tunnel } ]
    when "a route put back" then [ services, [ %(#{tunnel}.cloudflare_record.route["app.example.net"]), "update", route, route ], { held: its_tunnel } ]
    when "a record taken over" # the import reads back none of content, value and allow_overwrite
      own = { "account_id" => "acc", "routes" => [ "app.example.net" ], "taking" => [ "app.example.net" ], "takeovers" => { "app.example.net" => { "record" => "z/r", "from" => "t-9.cfargotunnel.com" } } }
      taking = change("services", files: [ { "services" => { "name" => "web-1" } }, { "tunnel" => own } ], path: "tf-config/projects/fleet/instance_web-1.services.yml")
      unread = route.merge("name" => "app", "content" => nil, "value" => nil, "allow_overwrite" => nil)
      [ taking, [ "cloudflare_record.route_app_example_net", "update", unread, route.merge("name" => "app"), {}, {}, { "id" => "z/r" } ], { held: its_tunnel } ]
    when "a new firewall rule" then [ access, [ 'module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]', "create", nil, rule ], { held: aliases } ]
    when "a new rule from the VPN"
      [ access, [ 'module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]', "create", nil, vpn_rule ], { held: aliases } ]
    when "a firewall rule changed" then [ access, [ 'module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]', "update", rule, rule ], { held: aliases } ]
    when "a new port forward" then [ access, [ 'module.access_tenant_shop.opnsense_firewall_nat_port_forward.internet["t1"]', "create", nil, port_forward(port: "8080", target: "opw_web", target_port: "443") ], { held: aliases } ]
    when "a port forward changed"
      forward = port_forward(port: "8080", target: "opw_web", target_port: "443")
      [ access, [ 'module.access_tenant_shop.opnsense_firewall_nat_port_forward.internet["t1"]', "update", forward, forward ], { held: aliases } ]
    when "a new alias" then [ access, [ 'module.access_tenant_shop.opnsense_firewall_alias.hosts["db-1"]', "create", nil, firewall_alias("opw_db", "db-1-vm.example.net") ], {} ]
    when "an alias changed"
      [ access, [ 'module.access_tenant_shop.opnsense_firewall_alias.hosts["db-1"]', "update", firewall_alias("opw_db", "db-1-vm.example.net"), firewall_alias("opw_db", "db-1-vm.example.net") ], {} ]
    when "a new alias a rule uses"
      user = planned('module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]', "create", after: firewall_rule(source: "opw_t_shop", to: "opw_db", port: "443", on: "opt7"))
      [ access, [ 'module.access_tenant_shop.opnsense_firewall_alias.hosts["db-1"]', "create", nil, firewall_alias("opw_db", "db-1-vm.example.net") ], { held: aliases, with: [ user ] } ]
    when "a migrated rule" then [ change("access_migrate", name: "tenant_shop", root: "network", files: access.files), [ 'module.access_tenant_shop.opnsense_firewall_filter.targets["t1"]', "update", rule, rule ], { held: aliases } ]
    when "an outbound rule moved" then [ change("move", root: "ci", source_root: "legacy/fleet"), [ 'module.access_web-1.opnsense_firewall_filter.egress["e1"]', "update", rule, rule ], { held: aliases, on: "network" } ]
    when "a tenant's port group"
      group = { "name" => "t_shop", "vlan_id" => 2702, "virtual_switch_name" => "vSwitch0", "host_system_id" => "host", "allow_promiscuous" => false, "active_nics" => nil }
      [ tenant, [ 'vsphere_host_port_group.tenant["shop"]', "create", nil, group, { "key" => true, "computed_policy" => true } ], { on: "host" } ]
    when "a tenant's VLAN" then [ tenant, [ 'module.tenant["shop"].opnsense_interfaces_vlan.this', "create", nil, { "tag" => 2702, "parent" => "igb1", "description" => "opw t_shop", "priority" => 0, "device" => "" } ], {} ]
    when "a tenant's addresses"
      kea = { "subnet" => "198.51.100.0/28", "pools" => [ "198.51.100.2-198.51.100.14" ], "routers" => [ "198.51.100.1" ], "dns_servers" => [ "198.51.100.1" ], "ntp_servers" => [ "198.51.100.1" ],
              "match_client_id" => false, "auto_collect" => false, "description" => "opw t_shop" }
      [ tenant, [ 'module.tenant["shop"].opnsense_kea_subnet.this[0]', "create", nil, kea ], {} ]
    when "a tenant's rule" then [ tenant, [ 'module.tenant["shop"].opnsense_firewall_filter.last[0]', "create", nil, rule.merge("sequence" => 9000) ], { held: aliases } ]
    end
  end

  SCENARIOS = [ "a new instance", "a new address", "a new volume", "an instance resized", "an instance given a volume", "an instance rebuilt", "an instance created again", "a rebuild's marker", "an instance moved", "an instance's address moved with it", "an instance renamed", "its DNS name with it", "a rule on it with it", "an alias of it with it", "an address read again",
                "a volume grown", "a volume deleted", "a volume detached for its deletion", "a new hostname", "a hostname changed", "a path that skips sign-in", "a new allow policy", "a new bypass policy", "an allow policy changed", "an allow list's save", "a new tunnel", "a tunnel's secret",
                "a new route", "a route put back", "a record taken over", "a new firewall rule", "a new rule from the VPN", "a firewall rule changed", "a new port forward", "a port forward changed", "a new alias", "an alias changed", "a new alias a rule uses", "a migrated rule",
                "an outbound rule moved", "a tenant's port group", "a tenant's VLAN", "a tenant's addresses", "a tenant's rule" ].freeze

  def summary(change, action, after, held: {}, with: [], on: nil)
    address, actions, before, _, unknown, sensitive, importing = action
    plan = plan_of(planned(address, actions, before:, after:, unknown: unknown || {}, sensitive: sensitive || {}, importing:), *with, held:, variables: network)
    described_class.for(change, on ? Runs::CombinedPlan.new(on => plan) : plan, services: change.kind == "services" ? Runs::ChangeSummary::ServiceRules::Facts.new(before: {}, after: {}, catalog: nil, recaps: []) : nil)
  end

  def words(facts) = [ *facts["rows"].flat_map { [ _1["label"], _1["was"], _1["value"], _1["note"], *_1["lines"] ] }, *facts["effects"].map { _1["text"] } ].compact

  # Each setting's path in a resource's values.
  def settings(value, path = [])
    if value.is_a?(Hash) && value.any? then value.flat_map { |key, inner| settings(inner, path + [ key ]) }
    elsif value.is_a?(Array) && value.any?(Hash) then value.each_with_index.flat_map { |inner, i| settings(inner, path + [ i ]) }
    else [ path ]
    end
  end

  def odd(value)
    case value
    when Integer, Float then value + 7
    when true, false then !value
    when Array then [ "odd-one" ]
    else "odd-one"
    end
  end

  def with(values, path, value)
    values = values.deep_dup
    *into, last = path
    into.each_with_index.reduce(values) { |at, (key, i)| at[key] ||= (into[i + 1] || last).is_a?(Integer) ? [] : {} }[last] = value
    values
  end

  def key_of(path) = path.each_with_object(+"") { |part, name| name << (part.is_a?(Integer) ? "[]" : "#{'.' unless name.empty?}#{part}") }

  # What the page calls the values it doesn't give as they are.
  CALLED = { 4096 => "4 GB", "24h" => "24 hours", "net-1" => "the private network", "opt7" => "tenant shop", "opt12" => "VPN", "opw_t_shop" => "tenant shop (198.51.100.0/28)",
             "opw_web" => "web-1 (web-1-vm.example.net)", "wan" => "the internet", "wanip" => "the internet", "p-office" => "Allow list office", "t-1.cfargotunnel.com" => "this tunnel", "pass" => "→", true => "anywhere but", false => "→ web-1" }.freeze

  def shows?(words, value) = Array(value).all? { |one| words.any? { _1.downcase.include?(CALLED.fetch(one, one).to_s.downcase) } }

  SCENARIOS.each do |name|
    it "shows or lists each setting of #{name}" do
      change, action, rest = scenario(name)
      address, actions, before, after, unknown, = action
      plain = summary(change, action, after, **rest)
      type = planned(address, actions)["type"]
      expect(plain["also"]).to be_empty unless actions == "update" && before == after # as it is, all of it is said
      held = after || before # a delete has only what it was
      odd_ones = settings(held).to_h { |path| [ path, odd(held.dig(*path)) ] }.merge(OTHERS.fetch(type, {}))
      left_out = odd_ones.filter_map do |path, value|
        next if unknown.to_h.dig(path.first) == true || Runs::PlanSettings.provider_only?(type, Runs::PlanAction::Leaf.new(path:, before: nil, after: nil, hidden: false, unknown: false, added: false, dropped: false))
        next if after && actions != "create" && before.dig(*path) == value # then nothing changes

        facts = after ? summary(change, action, with(after, path, value), **rest) : summary(change, [ address, actions, with(before, path, value) ], nil, **rest)
        listed = facts["also"].any? { _1["address"] == address } && !facts["complete"]
        said = words(facts)
        shown = said != words(plain) && shows?(said, value) && (%w[create delete].include?(actions) || shows?(said, before.dig(*path)))
        "#{name}: #{key_of(path)}" unless listed || shown
      end
      expect(left_out.uniq).to match_array(EXCEPTIONS.keys.select { _1.start_with?("#{name}: ") })
    end
  end

  it "has a scenario for every type a rule describes, and a reason for every exception" do
    described = SCENARIOS.map { |name| scenario(name)[1].first(2).then { |address, actions| planned(address, actions)["type"] } }.uniq
    expect(described).to match_array(Runs::ChangeSummary::Harmless::HARMLESS.keys)
    expect(described - [ "terraform_data" ]).to match_array(Runs::PlanSettings::READABLE.keys)
    expect(EXCEPTIONS.values).to all(be_present)
    expect(Runs::ChangeSummary::Harmless::HARMLESS.values.flat_map(&:values)).to all(match([ be_present, be_a(Proc) ]))
  end
end
