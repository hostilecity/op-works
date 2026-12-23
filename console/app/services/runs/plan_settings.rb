module Runs
  # The settings of the resources op-works uses (CHANGE-PAGE), from the providers' schemas at the versions the roots lock
  # (VERSIONS; plan_settings_spec.rb fails when a lock file moves, so the tables are read against the new source): which a summary may show, which only the provider
  # sets, and what each is when nobody sets it. A setting that isn't here has no rule: the summary names it, never its
  # value, and never says nothing else changes.
  #
  # Moving a provider to a version with new settings can only make a summary say more than it needs to, never less.
  module PlanSettings
    # What the tables below were last checked against, in each provider's own source at that tag. hashicorp/random 3 isn't
    # here: no root locks it until its first tunnel, and random_bytes takes one setting, its length.
    VERSIONS = { "hashicorp/vsphere" => "2.12.0", "cloudflare/cloudflare" => "4.52.8", "browningluke/opnsense" => "0.26.0" }.freeze

    # Top-level settings whose values may be shown and stored. A free-text one that could hold a secret (an annotation,
    # user data, a TXT record's content) is left out.
    READABLE = {
      "vsphere_virtual_machine" => %w[name num_cpus num_cores_per_socket memory disk network_interface guest_id firmware enable_disk_uuid scsi_type scsi_controller_count
                                      cpu_hot_add_enabled cpu_hot_remove_enabled memory_hot_add_enabled nested_hv_enabled efi_secure_boot_enabled cpu_limit cpu_reservation memory_limit
                                      memory_reservation cpu_share_level memory_share_level hardware_version latency_sensitivity resource_pool_id datastore_id host_system_id folder
                                      datacenter_id wait_for_guest_net_timeout wait_for_guest_net_routable wait_for_guest_ip_timeout shutdown_wait_timeout force_power_off],
      "vsphere_virtual_disk" => %w[size vmdk_path datastore datacenter type adapter_type create_directories],
      "vsphere_host_port_group" => %w[name vlan_id virtual_switch_name host_system_id allow_promiscuous allow_mac_changes allow_forged_transmits],
      "cloudflare_record" => %w[name type ttl proxied priority zone_id allow_overwrite content value],
      "cloudflare_zero_trust_access_application" => %w[name domain type session_duration allowed_idps auto_redirect_to_identity policies app_launcher_visible skip_interstitial
                                                       http_only_cookie_attribute same_site_cookie_attribute enable_binding_cookie self_hosted_domains account_id],
      "cloudflare_zero_trust_access_policy" => %w[name decision session_duration precedence account_id],
      "cloudflare_zero_trust_tunnel_cloudflared" => %w[name config_src account_id],
      "random_bytes" => %w[length],
      "opnsense_firewall_filter" => %w[enabled sequence no_xmlrpc_sync description categories interface filter stateful_firewall],
      "opnsense_firewall_nat_port_forward" => %w[enabled sequence interface ip_protocol protocol source destination target log nat_reflection description],
      "opnsense_firewall_alias" => %w[enabled name type ip_protocol interface content categories update_freq stats description],
      "opnsense_interfaces_vlan" => %w[description tag priority parent device],
      "opnsense_kea_subnet" => %w[subnet pools match_client_id auto_collect routers static_routes dns_servers domain_name domain_search ntp_servers time_servers next_server
                                  tftp_server tftp_bootfile description]
    }.freeze

    # Settings no file can set: the provider's own record of the thing, whatever it says.
    PROVIDER_ONLY = {
      "vsphere_virtual_machine" => %w[id change_version default_ip_address guest_ip_addresses imported moid power_state reboot_required uuid vapp_transport vmware_tools_status vmx_path
                                      disk[].key disk[].device_address disk[].uuid network_interface[].key network_interface[].device_address],
      "vsphere_virtual_disk" => %w[id],
      "vsphere_host_port_group" => %w[id computed_policy key ports],
      "cloudflare_record" => %w[id created_on hostname metadata modified_on proxiable],
      "cloudflare_zero_trust_access_application" => %w[id aud],
      "cloudflare_zero_trust_access_policy" => %w[id],
      "cloudflare_zero_trust_tunnel_cloudflared" => %w[id cname tunnel_token],
      "random_bytes" => %w[base64 hex],
      "terraform_data" => %w[id output],
      "opnsense_firewall_filter" => %w[id], "opnsense_firewall_nat_port_forward" => %w[id], "opnsense_firewall_alias" => %w[id],
      "opnsense_interfaces_vlan" => %w[id], "opnsense_kea_subnet" => %w[id]
    }.freeze

    # Of those, what an approval binds to all the same (TerraformPlan#fingerprint), as it shows what the apply would do:
    # - id of anything, and a VM's uuid and moid, and its disks' and cards' own: which thing, disk or card it is done to;
    # - reboot_required: whether the apply restarts the VM;
    # - power_state: a running VM is shut down for some changes, and one that is off isn't;
    # - vapp_transport: whether the provider takes a CD drive for its own;
    # - a port group's key, and the policy in force on it, which a setting left out of the file takes from the switch.
    BINDING = {
      "vsphere_virtual_machine" => %w[uuid moid reboot_required power_state vapp_transport disk[].key disk[].device_address disk[].uuid network_interface[].key network_interface[].device_address],
      "vsphere_host_port_group" => %w[key computed_policy]
    }.freeze

    # What the provider shuts a running VM down for, when an update changes it (its reboot_required, set as it applies, so a
    # plan rarely shows it): everything read with getWithRestart, getBoolWithRestart or GetWithRestart, or that calls
    # SetRestart or sets reboot_required, and the controllers NormalizeBus makes or swaps. Some only sometimes: more CPUs or
    # memory with hot-add on, a card with VMware Tools running, extra_config with extra_config_reboot_required off, a lower
    # hardware_version. They count all the same: a question too many is better than a restart nobody was asked about.
    # One that no plan shows: the provider doesn't read back how many controllers there are, so a SATA, IDE or NVMe one
    # removed by hand in ESXi is made again at the VM's next update, with a restart.
    RESTARTS = {
      "vsphere_virtual_machine" => %w[num_cpus num_cores_per_socket memory cpu_hot_add_enabled cpu_hot_remove_enabled memory_hot_add_enabled guest_id alternate_guest_name firmware hardware_version
                                      efi_secure_boot_enabled enable_disk_uuid enable_logging hv_mode ept_rvi_mode nested_hv_enabled vbs_enabled vvtd_enabled cpu_performance_counters_enabled
                                      swap_placement_policy tools_upgrade_policy run_tools_scripts_after_power_on run_tools_scripts_after_resume run_tools_scripts_before_guest_standby
                                      run_tools_scripts_before_guest_shutdown run_tools_scripts_before_guest_reboot extra_config vapp pci_device_id
                                      scsi_type scsi_bus_sharing scsi_controller_count sata_controller_count ide_controller_count nvme_controller_count
                                      disk[].disk_mode disk[].write_through disk[].disk_sharing disk[].unit_number disk[].controller_type
                                      network_interface[].adapter_type network_interface[].physical_function]
    }.freeze

    # Settings the provider picks when a new thing's file leaves them out, so only known after the apply.
    PICKED = {
      "vsphere_virtual_machine" => %w[annotation cpu_share_count datastore_id ept_rvi_mode guest_id hardware_version host_system_id hv_mode memory_share_count storage_policy_id
                                      disk[].datastore_id disk[].path disk[].storage_policy_id network_interface[].bandwidth_share_count network_interface[].mac_address],
      "cloudflare_record" => %w[ttl value],
      "cloudflare_zero_trust_access_application" => %w[domain_type]
    }.freeze

    DISK = { "disk_mode" => "persistent", "disk_sharing" => "sharingNone", "thin_provisioned" => true, "io_limit" => -1, "io_share_level" => "normal", "controller_type" => "scsi" }.freeze
    CARD = { "adapter_type" => "vmxnet3", "bandwidth_limit" => -1, "bandwidth_share_level" => "normal" }.freeze
    STATES = %w[timeout adaptive_timeouts.start adaptive_timeouts.end max.states max.source_nodes max.source_states max.source_connections max.new_connections.count
                max.new_connections.seconds].freeze

    PRIORITIES = %w[priority.match priority.set priority.low_delay_set].freeze

    # What a setting is when nobody sets it, where that isn't empty, zero or false.
    DEFAULTS = {
      "vsphere_virtual_machine" => {
        "boot_retry_delay" => 10_000, "cpu_limit" => -1, "cpu_share_level" => "normal", "extra_config_reboot_required" => true, "firmware" => "bios", "force_power_off" => true,
        "ide_controller_count" => 2, "latency_sensitivity" => "normal", "memory_limit" => -1, "memory_share_level" => "normal", "migrate_wait_timeout" => 30, "num_cores_per_socket" => 1,
        "poweron_timeout" => 300, "run_tools_scripts_after_power_on" => true, "run_tools_scripts_after_resume" => true, "run_tools_scripts_before_guest_shutdown" => true,
        "run_tools_scripts_before_guest_standby" => true, "scsi_bus_sharing" => "noSharing", "scsi_controller_count" => 1, "scsi_type" => "pvscsi", "shutdown_wait_timeout" => 3,
        "swap_placement_policy" => "inherit", "sync_time_with_host" => true, "tools_upgrade_policy" => "manual", "wait_for_guest_net_routable" => true, "wait_for_guest_net_timeout" => 5
      }.merge(DISK.transform_keys { "disk[].#{_1}" }, CARD.transform_keys { "network_interface[].#{_1}" }),
      "vsphere_virtual_disk" => { "adapter_type" => "lsiLogic" },
      "cloudflare_zero_trust_access_application" => { "app_launcher_visible" => true, "session_duration" => "24h", "type" => "self_hosted" },
      "opnsense_firewall_filter" => {
        "enabled" => true, "filter.ip_protocol" => "inet", "filter.quick" => true, "filter.source.net" => "any", "filter.destination.net" => "any", "stateful_firewall.type" => "keep"
      }.merge(STATES.to_h { [ "stateful_firewall.#{_1}", -1 ] }, PRIORITIES.to_h { [ _1, -1 ] }),
      "opnsense_firewall_nat_port_forward" => { "enabled" => true, "ip_protocol" => "inet", "source.net" => "any", "destination.net" => "any", "nat_reflection" => "default" },
      "opnsense_firewall_alias" => { "enabled" => true, "update_freq" => -1 },
      "opnsense_kea_subnet" => { "match_client_id" => true, "auto_collect" => true }
    }.freeze

    module_function

    # Whether nobody chose what the setting is: the provider keeps it, or it is a new thing's and is what it is when left
    # out. Every other changed setting has to be said by a rule, or be on ChangeSummary::HARMLESS.
    def nobodys?(action, leaf)
      return true if provider_only?(action.type, leaf)
      return false if leaf.hidden
      return false unless action.create? || action.replace? || leaf.added

      leaf.unknown ? picked?(action, leaf) : fresh?(action, leaf)
    end

    # What a thing made again keeps only when its file says so: picked anew, one that had another value loses it.
    CHOSEN = { "annotation" => [ "" ], "storage_policy_id" => [ "" ], "disk[].storage_policy_id" => [ "" ], "hv_mode" => [ "", "hvAuto" ], "ept_rvi_mode" => [ "", "automatic" ],
               "guest_id" => [], "network_interface[].mac_address" => [] }.freeze

    def picked?(action, leaf)
      return false unless PICKED.fetch(action.type, []).include?(leaf.key)

      leaf.before.nil? || !CHOSEN.key?(leaf.key) || CHOSEN.fetch(leaf.key).include?(leaf.before)
    end

    def provider_only?(type, leaf) = within?(leaf.key, PROVIDER_ONLY.fetch(type, []))

    # Whether a setting (a Leaf's key) only reports on the thing as it is, so it may move between two plans of one change with
    # nothing else done: no file can set it, and it isn't one an approval binds to. Never one of a type that isn't listed.
    def reported?(type, key)
      within?(key, PROVIDER_ONLY.fetch(type, [])) && !within?(key, [ "id", *BINDING.fetch(type, []) ])
    end

    # Whether the VM is shut down for a setting that an update changes. A disk added or taken off isn't: that is done with
    # the VM on. A card that comes or goes counts by its adapter_type. Unset and zero or off are the same to the provider.
    def restarts?(type, leaf)
      return false if leaf.added || leaf.dropped || (!leaf.unknown && [ leaf.before, leaf.after ].all? { _1.blank? || _1 == 0 })

      RESTARTS.fetch(type, []).any? { |setting| setting.include?("[]") ? leaf.key == setting : leaf.top == setting }
    end

    def within?(key, settings) = settings.any? { key == _1 || key.start_with?("#{_1}.") }

    # Whether a new thing's setting is what it is when nobody sets it.
    def unset?(type, leaf) = unset_value?(type, leaf.key, leaf.after)

    # The same for one made again, unless what it replaces had it set: then it is a change.
    def fresh?(action, leaf) = unset?(action.type, leaf) && (action.create? || leaf.added || unset_value?(action.type, leaf.key, leaf.before))

    # nil is what a side that doesn't mention it says.
    def unset_value?(type, key, value)
      return true if value.nil?

      defaults = DEFAULTS.fetch(type, {})
      return value == defaults[key] if defaults.key?(key)

      value.blank? || value == 0
    end

    # Whether the setting's value may be shown: a list of its own type's, and a DNS record's content only for a record
    # that is an address or a name.
    def readable?(action, leaf)
      return false unless READABLE.fetch(action.type, []).include?(leaf.top)
      return true unless action.type == "cloudflare_record" && %w[content value].include?(leaf.top)

      [ action.before("type"), action.after("type") ].compact.all? { %w[A AAAA CNAME].include?(_1) }
    end
  end
end
