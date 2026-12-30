module Runs
  class ChangeSummary
    # The settings a described action may change without the summary saying so: a short list, each with its reason and
    # the test that makes it harmless here. Anything else a rule leaves out is listed (ChangeSummary#vouched?), so a rule
    # can't claim a setting by itself. change_settings_spec.rb changes every setting of every described type in turn and
    # holds the same exceptions, each with its reason.
    module Harmless
      private

      MADE = ->(action, _) { action.create? || action.replace? }
      CONSOLES = /\A(?:opw|op-works) ?/ # what the console's own firewall objects are described as
      # The provider's own order for OPNsense's rules: modules/access and modules/tenant_access put theirs at 5000,
      # modules/tenant its own at these.
      SEQUENCES = { "tenant" => [ 4100, 4105, 4108, 4110, 4120, 4130, 8900, 8910, 9000 ], "access" => [ 5000 ] }.freeze
      # VMware's range for addresses set by hand, which the console picks from (MacAddress).
      STATIC_MAC = /\A00:50:56:[0-3]\h:\h\h:\h\h\z/i
      FIRST_BOOT = %w[guestinfo.metadata guestinfo.metadata.encoding guestinfo.userdata guestinfo.userdata.encoding].freeze

      placed = "the host's own datacenter, pool or datastore, which every instance is on"
      own_words = "the console's own label for it, which the rule isn't read from"
      place = ->(action, leaf) { leaf.before.blank? && (leaf.added || MADE.(action, leaf)) && placed?(action, leaf) }
      labelled = ->(_, leaf) { leaf.after.to_s.match?(CONSOLES) }
      ordered = lambda do |action, leaf|
        action.create? && SEQUENCES[action.address.start_with?("module.tenant[") ? "tenant" : "access"].include?(leaf.after)
      end

      HARMLESS = {
        "vsphere_virtual_machine" => {
          "datacenter_id" => [ placed, place ], "resource_pool_id" => [ placed, place ], "datastore_id" => [ placed, place ], "host_system_id" => [ placed, place ], "disk[].datastore_id" => [ placed, place ],
          "guest_id" => [ "vSphere's name for the image's system, which the image's row says", ->(action, leaf) { MADE.(action, leaf) && images_guest?(action, leaf.after) } ],
          "enable_disk_uuid" => [ "what lets a guest tell its volumes apart: on from the start for every instance the console requests, so its first volume needn't restart it, and otherwise on with the first one",
                                  ->(action, leaf) { leaf.before.blank? && (action.create? && leaf.after == true || leaf.after == action.disks("after").to_h.values.any? { _1["attach"] } && (action.create? || action.changed.any? { _1.added && _1.key == "disk[].attach" })) } ],
          "network_interface[].use_static_mac" => [ "goes with the card's address", ->(action, leaf) { MADE.(action, leaf) && leaf.after == ![ nil, PlanAction::LATER ].include?(action.after("network_interface", 0, "mac_address")) } ],
          "network_interface[].mac_address" => [ "the console's pick from the range for it, on a card that had none", ->(action, leaf) { action.create? && leaf.after.to_s.match?(STATIC_MAC) } ],
          "ovf_deploy[].disk_provisioning" => [ "how every image is copied, whose row says which", ->(action, leaf) { leaf.after == "thin" && leaf.before.nil? && MADE.(action, leaf) } ],
          "disk[].label" => [ "what the provider knows the disk by", ->(action, leaf) { leaf.added || MADE.(action, leaf) } ],
          "disk[].attach" => [ "whether it is a volume or the system disk, whose words say which", ->(_, leaf) { leaf.added } ],
          "disk[].unit_number" => [ "its slot, which a guest doesn't go by", ->(_, leaf) { leaf.added } ],
          "disk[].io_share_count" => [ "a normal share, as every disk's", ->(_, leaf) { leaf.added && leaf.after == 1000 } ],
          "disk[].size" => [ "a volume's size is its own resource's, whose row says it", ->(action, leaf) { sized_by_its_own?(action, leaf) } ]
        }.merge(FIRST_BOOT.to_h { |key| [ "extra_config.#{key}", [ "the first boot's data, made from this same request; it holds keys, so it is never shown", ->(action, leaf) { leaf.before.blank? && MADE.(action, leaf) } ] ] }),
        "vsphere_virtual_disk" => {
          "type" => [ "how every volume is stored", ->(action, leaf) { action.create? && leaf.after == "thin" } ],
          "create_directories" => [ "makes the volume's folder", ->(action, leaf) { action.create? && leaf.after == true } ],
          "datastore" => [ placed, place ], "datacenter" => [ placed, place ]
        },
        "vsphere_host_port_group" => { "host_system_id" => [ "the one host", place ] },
        "cloudflare_record" => {
          "type" => [ "an address is an A record, a tunnel's hostname a CNAME", ->(action, leaf) { action.create? && leaf.after == (route?(action) ? "CNAME" : "A") } ],
          "ttl" => [ "how long resolvers keep it, as every record of its kind", ->(action, leaf) { leaf.after == (route?(action) ? 1 : 300) && (action.create? || (route?(action) && action.after("proxied") == true)) } ],
          "proxied" => [ "a tunnel's hostname is, an instance's address isn't", ->(action, leaf) { action.create? && leaf.after == route?(action) } ],
          "allow_overwrite" => [ "off, as when nobody sets it", ->(_, leaf) { leaf.after == false } ],
          "content" => [ "the new instance's address or the new tunnel's, known once there is one; or in a move, the one the instance has until it gets its new one, as the record's row says",
                         ->(action, leaf) { (action.create? && (leaf.unknown || (route?(action) && this_tunnel?(action, leaf.after)))) || own_address?(action, leaf.after) } ],
          "value" => [ "content's old name, always the same as it", ->(action, leaf) { leaf.unknown || leaf.after == action.after("content") } ]
        },
        "cloudflare_zero_trust_access_application" => {
          "account_id" => [ "the one account", ->(action, leaf) { action.create? && one_account?(action, leaf.after) } ],
          "allowed_idps" => [ "a code by email, the console's one way to sign in", ->(action, leaf) { action.create? && leaf.after.present? && leaf.after == [ plan_of(action).variable("access_otp_idp_id") ] } ],
          "auto_redirect_to_identity" => [ "goes straight to the one way to sign in, where there is one", ->(action, leaf) { action.create? && leaf.after == action.address.include?(".host[") } ]
        },
        "cloudflare_zero_trust_access_policy" => {
          "account_id" => [ "the one account", ->(action, leaf) { action.create? && one_account?(action, leaf.after) } ],
          "decision" => [ "lets in or skips, as the rows of the hostnames that use it say", ->(action, leaf) { action.create? && leaf.after == (allows?(action) ? "allow" : "bypass") } ],
          "name" => [ "the console's own label for it", ->(action, leaf) { action.create? && !allows?(action) && leaf.after == "op-works: bypass" } ],
          "include[].email" => [ "an allow list's addresses, which the plan hides and the console shows", ->(action, _) { allows?(action) } ],
          "include[].everyone" => [ "who a path that skips sign-in lets in, as its row says", ->(action, leaf) { action.create? && leaf.after == !allows?(action) } ]
        },
        "cloudflare_zero_trust_tunnel_cloudflared" => {
          "account_id" => [ "the one account", ->(action, leaf) { action.create? && one_account?(action, leaf.after) } ],
          "secret" => [ "made by this plan for this tunnel, and never shown", ->(action, _) { action.create? } ],
          "config_src" => [ "its routes are the services file's", ->(action, leaf) { action.create? && leaf.after == "local" } ]
        },
        "random_bytes" => { "length" => [ "how long the tunnel's secret is", ->(action, leaf) { action.create? && leaf.after == 32 } ] },
        "terraform_data" => { "input" => [ "a number, only for telling Terraform to rebuild", ->(_, _) { true } ] },
        "opnsense_firewall_filter" => {
          "description" => [ own_words, labelled ], "sequence" => [ "after the owner's rules, as the console's all are", ordered ], "filter.direction" => [ "traffic coming in, as every rule's", ->(action, leaf) { action.create? && leaf.after == "in" } ],
          "source_routing.disable_reply_to" => [ "answers to the VPN go back as they are routed, as to every other network", ->(action, leaf) { action.create? && leaf.after == vpn_reaches(action, :after).present? } ]
        },
        "opnsense_firewall_nat_port_forward" => { "description" => [ own_words, labelled ], "sequence" => [ "after the owner's rules, as the console's all are", ordered ] },
        "opnsense_firewall_alias" => {
          "description" => [ own_words, labelled ], "name" => [ "only how a rule refers to it, whose row reads its addresses", ->(action, leaf) { action.create? && leaf.after.to_s.start_with?("opw_") } ],
          "ip_protocol" => [ "only read for a list of countries, read again on every change", ->(_, leaf) { leaf.unknown } ],
          "type" => [ "what its content is, by what it is for", ->(action, leaf) { action.create? && leaf.after == alias_type(action) } ]
        },
        "opnsense_interfaces_vlan" => { "description" => [ own_words, labelled ] },
        "opnsense_kea_subnet" => {
          "description" => [ own_words, labelled ],
          "auto_collect" => [ "off, so OPNsense adds nothing to the gateway, DNS and time server the row says", ->(action, leaf) { action.create? && leaf.after == false } ],
          "match_client_id" => [ "off, so an instance keeps its address when it is rebuilt, as on every tenant's network", ->(action, leaf) { action.create? && leaf.after == false } ]
        }
      }.freeze

      # What only its reason vouches for though the plan hides it: secrets and addresses no page shows.
      UNSEEN = [ "secret", "include[].email", *FIRST_BOOT.map { "extra_config.#{_1}" } ].freeze

      # A switch the console has one way on a thing of this kind, whatever the provider's default is: it has to pass its
      # own test, so the default isn't then just what nobody set.
      def switch?(action, leaf) = [ true, false ].include?(leaf.after) && HARMLESS.fetch(action.type, {}).key?(leaf.key)

      def harmless?(action, leaf)
        return false if leaf.hidden && !UNSEEN.include?(leaf.key)

        _why, test = HARMLESS.dig(action.type, leaf.key)
        test ? instance_exec(action, leaf, &test) : false
      end

      # Whether a volume's size on its instance is what its own resource says: the same, not known yet on one just added,
      # or left out (null) while the resource's size stays as it was.
      def sized_by_its_own?(action, leaf)
        size = volume_sizes(action)[leaf.path[1]] or return false
        return leaf.added if leaf.unknown

        leaf.after == size || (leaf.after.nil? && volume_sizes(action, side: "before")[leaf.path[1]] == size)
      end

      # Whether it is on the datacenter, host or datastore the plan's own lookups found.
      def placed?(action, leaf)
        type, field = { "datacenter_id" => %w[vsphere_datacenter id], "datacenter" => %w[vsphere_datacenter name], "datastore_id" => %w[vsphere_datastore id], "disk[].datastore_id" => %w[vsphere_datastore id],
                        "datastore" => %w[vsphere_datastore name], "host_system_id" => %w[vsphere_host id], "resource_pool_id" => %w[vsphere_host resource_pool_id] }.fetch(leaf.key)
        leaf.after.present? && plan_of(action).resources_of(type, data: true).values.any? { _1[field] == leaf.after }
      end

      # Whether it is the guest ID of the image's family; of any family's when the console doesn't know the image.
      def images_guest?(action, guest)
        family = Image.find_by(ova_path: action.after("ovf_deploy", 0, "local_ovf_path").to_s)&.family
        (family ? [ ImageFamilies[family] ] : ImageFamilies.all.values).compact.any? { _1.guest_id == guest }
      end

      def one_account?(action, id)
        plan = plan_of(action)
        id.present? && [ plan.variable("cloudflare_account_id"), @change.tunnel_values.to_h["account_id"] ].compact.include?(id)
      end

      def route?(action) = action.address.match?(/\Amodule\.tunnel_[^.]+\.cloudflare_record\.route\[/) || Generated::TunnelFile.hostname_at(action.address).present?

      def allows?(action) = action.address.match?(/\.cloudflare_zero_trust_access_policy\.allow\[/)

      # Whether a record's content is the ID of the tunnel in its own module, or for one taken over, of the change's.
      def this_tunnel?(action, content)
        id = plan_of(action).resources_of("cloudflare_zero_trust_tunnel_cloudflared")["#{action.address[/\Amodule\.[^.]+/] || "module.tunnel_#{@name}"}.cloudflare_zero_trust_tunnel_cloudflared.this"].to_h["id"]
        id.present? && content == "#{id}.cfargotunnel.com"
      end

      def alias_type(action)
        case action.address
        when /\.opnsense_firewall_alias\.(?:host|hosts\["[^"]+"\]|sources\["[^"]+"\])\z/ then "host"
        when /\.opnsense_firewall_alias\.ports\["[^"]+"\]\z/ then "port"
        when /\.opnsense_firewall_alias\.net\[0\]\z/ then "network"
        end
      end
    end
  end
end
