module Generated
  # One tenant's access rules (ACCESS-PORTS, ADR 0016 as amended): tf-config/projects/network/access_tenant_<name>.tf, a
  # call of modules/tenant_access with the tenant's inbound rules and outbound rules, with the generated header (FR-2.4).
  # It replaces the access_<vm>.tf files of the tenant's VMs. A VM only exposes ports (PortExposure, in the console's
  # database: ADR 0001's exception); a rule is a source and the VM ports picked for it, its targets, and only a targeted
  # port is in the file, copied in with its VM's DNS name so the file stands alone. Written so terraform fmt leaves it as
  # it is: every object on one line. A rule's note (its reason) is in the file too, so editing a note changes the file
  # like any other change, and the note is in git: before, a note-only edit wrote the same bytes and its change was
  # refused as "nothing to change", so the note never reached main (owner bug, 2026-12-16).
  #
  # state: { "tenant" => its name,
  #          "vms" => { vm => { "host" => DNS name, "ports" => { port => { "ports" => ["5432"], "protocol" => "TCP" } } } },
  #          "rules" => [ { "id" => "r1a2b3c", "from" => "tenant"|"network"|"instance"|"internet", "source" => ...,
  #                         "source_host" => ..., "source_network" => ... (a legacy VM's), "reason" => text,
  #                         "targets" => [ { "id" => "t1a2b3c", "vm" => name, "port" => name, "wan_port" => 8443 } ] } ],
  #          "egress" => [ { "id" => "e1a2b3c", "alias" => name, "ports" => "443", "protocol" => "TCP", "reason" => text } ],
  #          "openings" => [ { "id" => "o1a2b3c", "from" => a rail's key, "vm" => name, "port" => name } ],
  #          "moved" => [ { "from" => address, "to" => address } ] }
  #
  # An opening lets every instance of one of the tenant's rails reach a port that an instance on the rail behind it exposes
  # (RailOpenings, ADR 0026). Only written when there is one.
  #
  # An instance and an outbound rule may name the rail they are on ("rail" => its key, TenantRail, ADR 0026), and a source may
  # be one. Without it they are on the network that has the tenant's name, so it is only written for another: a tenant with
  # that one alone has the file it always had.
  #
  # A target's id keys its filter and is kept on edits, so adding or removing one target creates or destroys only its
  # own. A target migrated from a VM's access file keeps its grant's id (g1a2b3c), and the migration (AccessMigration)
  # adds moved blocks from the old module's addresses, which the next write of the file drops.
  class TenantAccessFile
    PATH = %r{\Atf-config/projects/network/access_tenant_(?<tenant>[a-z][a-z0-9-]{0,23})\.tf\z}
    RULE_ID = /\Ar[0-9a-f]{6}\z/
    TARGET_ID = /\A[gt][0-9a-f]{6}\z/ # g: a migrated grant's id; t: a target made here
    EGRESS_ID = /\Ae[0-9a-f]{6}\z/
    OPENING_ID = /\Ao[0-9a-f]{6}\z/
    PORT_NAME = AccessFile::EXPOSURE
    FROM = AccessFile::FROM
    # A moved block's ends: an old access_<vm> module's resource, and this file's own.
    ADDRESS = /\Amodule\.access_(?:tenant_)?[a-z][a-z0-9-]{0,62}\.opnsense_firewall_(?:alias|filter|nat_port_forward)\.[a-z_]+(?:\["[A-Za-z0-9\/._-]+"\])?\z/

    attr_reader :tenant, :state

    def self.path_for(tenant) = "tf-config/projects/network/access_tenant_#{tenant}.tf"

    def self.module_name(tenant) = "access_tenant_#{tenant}"

    def self.new_id(kind) = AccessFile.new_id(kind)

    # One port, or a range as the file has it (8000:8010).
    def self.port?(value)
      return false unless value.is_a?(String) && AccessFile::PORT.match?(value)

      value.split(":").map(&:to_i).then { |nums| nums.all? { (1..65_535).cover?(_1) } && (nums.size == 1 || nums[0] < nums[1]) }
    end

    # A note as it's saved: shown in one table cell and written into the file, so line breaks and tabs become one space and
    # every other control character goes, then trimmed to REASON characters.
    def self.note(value) = value.to_s.gsub(/[\t\n\r\v\p{Zl}\p{Zp}]+/, " ").gsub(/[[:cntrl:]]/, "").strip.first(AccessFile::REASON)

    # The alias names, as the per-VM files had them (AccessFile.alias_name), so a migrated object keeps its name.
    def self.host_alias(vm) = AccessFile.alias_name("host", vm)

    def self.port_alias(vm, port) = AccessFile.alias_name("port", vm, port)

    def self.source_alias(vm, target) = AccessFile.alias_name("source", vm, target)

    # posture: the tenant's, which limits its rules (ADR 0024); by default its row's. It is that of the rail with the
    # tenant's name: a rule to an instance on another is limited by that one's.
    def initialize(tenant:, state:, posture: nil)
      raise ArgumentError, "tenant must be a new tenant's name" unless Tenants::Roots::NAME.match?(tenant.to_s)

      @tenant = tenant.to_s
      @posture = posture || Tenant.networked.find_by(key: @tenant)&.posture
      @state = check(state.deep_stringify_keys)
    end

    def name = tenant

    def path = self.class.path_for(tenant)

    def declarations = [ [ "module", self.class.module_name(tenant) ] ]

    # Nothing left: the file is deleted instead.
    def empty? = state["vms"].empty? && state["rules"].empty? && state["egress"].empty? && state["openings"].blank?

    def content = Header.wrap(body)

    def body
      vms = state["vms"].map do |vm, spec|
        ports = spec["ports"].map { |port, p| "#{quote(port)} = { alias = #{quote(self.class.port_alias(vm, port))}, ports = #{list(p['ports'])}, protocol = #{quote(p['protocol'])} }" }
        [ quote(vm), "{ #{"rail = #{quote(spec['rail'])}, " if spec['rail']}host = #{quote(spec['host'])}, host_alias = #{quote(self.class.host_alias(vm))}, ports = #{ports.empty? ? '{}' : "{ #{ports.join(', ')} }"} }" ]
      end
      rules = state["rules"].map { object(rule_values(_1)) }
      egress = state["egress"].map do |e|
        object([ [ "id", quote(e["id"]) ], *([ [ "rail", quote(e["rail"]) ] ] if e["rail"]), [ "alias", quote(e["alias"]) ], [ "ports", quote(e["ports"]) ], [ "protocol", quote(e["protocol"]) ], *([ [ "note", text(e["reason"]) ] ] if e["reason"].present?) ])
      end
      arguments = [ [ "source", quote("../../modules/tenant_access") ], [ "tenant", quote(tenant) ], [ "tenants", "local.tenant_access" ],
                    [ "interfaces", "var.network_interfaces" ], [ "wan_interface", "var.wan_interface" ] ]
      openings = state["openings"].to_a.map { |o| "    #{object([ [ "id", quote(o["id"]) ], [ "rail", quote(o["from"]) ], [ "vm", quote(o["vm"]) ], [ "port", quote(o["port"]) ] ])}," }
      moved = state["moved"].map { "\nmoved {\n  from = #{_1['from']}\n  to   = #{_1['to']}\n}\n" }.join
      <<~HCL + moved
        module #{quote(self.class.module_name(tenant))} {
        #{aligned(arguments, indent: 2)}

          vms = #{vms.empty? ? '{}' : "{\n#{aligned(vms, indent: 4)}\n  }"}

          rules = #{rules.empty? ? '[]' : "[\n#{rules.map { "    #{_1}," }.join("\n")}\n  ]"}

          egress = #{egress.empty? ? '[]' : "[\n#{egress.map { "    #{_1}," }.join("\n")}\n  ]"}#{"\n\n  openings = [\n#{openings.join("\n")}\n  ]" if openings.any?}
        }
      HCL
    end

    # Every target, with its rule: [[rule, target]].
    def targets = state["rules"].flat_map { |rule| rule["targets"].map { [ rule, _1 ] } }

    private

    def rule_values(rule)
      values = [ [ "id", quote(rule["id"]) ], [ "from", quote(rule["from"]) ] ]
      values << [ "note", text(rule["reason"]) ] if rule["reason"].present?
      values << [ "source", quote(rule["source"]) ] unless rule["from"] == "internet"
      values += [ [ "source_host", quote(rule["source_host"]) ], [ "source_network", quote(rule["source_network"]) ] ] if rule["from"] == "instance"
      targets = rule["targets"].map do |t|
        pairs = [ [ "id", quote(t["id"]) ], [ "vm", quote(t["vm"]) ], [ "port", quote(t["port"]) ] ]
        pairs << [ "source_alias", quote(self.class.source_alias(t["vm"], t["id"])) ] if rule["from"] == "instance"
        pairs << [ "wan_port", t["wan_port"].to_s ] if rule["from"] == "internet"
        object(pairs)
      end
      values << [ "targets", "[#{targets.join(', ')}]" ]
    end

    def check(state)
      raise ArgumentError, "the file is tenant #{tenant}'s, not #{state['tenant'].inspect}'s" unless state["tenant"] == tenant

      vms = state.fetch("vms", {})
      raise ArgumentError, "vms must be a mapping" unless vms.is_a?(Hash)

      vms = vms.sort.to_h { |vm, spec| [ vm, check_vm(vm, spec) ] }
      rules = Array(state["rules"]).map { check_rule(_1, vms) }
      check_posture(rules, vms)
      egress = Array(state["egress"]).map { check_egress(_1) }
      openings = Array(state["openings"]).map { check_opening(_1, vms) }
      raise ArgumentError, "a port is opened once to a rail" unless openings.map { _1.except("id") }.uniq.size == openings.size

      ids = rules.map { _1["id"] } + rules.flat_map { |r| r["targets"].map { _1["id"] } } + (egress + openings).map { _1["id"] }
      raise ArgumentError, "an id is used twice" unless ids.uniq.size == ids.size

      sources = rules.map { _1.values_at("from", "source") }
      raise ArgumentError, "a source has one rule in a tenant" unless sources.uniq.size == sources.size

      wan = rules.select { _1["from"] == "internet" }.flat_map { |r| r["targets"].map { _1["wan_port"] } }
      raise ArgumentError, "a WAN port is used twice" unless wan.uniq.size == wan.size

      moved = Array(state["moved"]).map { check_moved(_1) }
      { "tenant" => tenant, "vms" => vms, "rules" => rules, "egress" => egress, "moved" => moved, **(openings.any? ? { "openings" => openings } : {}) }
    end

    def check_vm(vm, spec)
      raise ArgumentError, "#{vm.inspect} isn't an instance's name" unless AccessFile::NAME.match?(vm.to_s)
      raise ArgumentError, "#{vm}'s host must be a DNS name" unless AccessFile::HOST.match?(spec["host"].to_s)

      ports = spec.fetch("ports", {})
      raise ArgumentError, "#{vm}'s ports must be a mapping" unless ports.is_a?(Hash)

      ports = ports.sort.to_h do |port, p|
        raise ArgumentError, "#{port.inspect} isn't a port's name: lowercase letters, digits and -" unless PORT_NAME.match?(port.to_s)
        list = Array(p["ports"])
        raise ArgumentError, "#{vm}'s #{port} needs ports, such as 5432 or 8000:8010" if list.empty? || list.size > 16 || !list.all? { port?(_1) }
        raise ArgumentError, "#{vm}'s #{port}'s protocol must be #{AccessFile::PROTOCOLS.join(', ')}" unless AccessFile::PROTOCOLS.include?(p["protocol"])

        [ port, { "ports" => list, "protocol" => p["protocol"] } ]
      end
      { "host" => spec["host"], "ports" => ports, **check_rail(vm, spec["rail"]) }
    end

    # The rail as the file has it: none for the one with the tenant's name.
    def check_rail(what, rail)
      return {} if rail.blank? || rail == tenant
      raise ArgumentError, "#{what}'s rail must be one of tenant #{tenant}'s" unless TenantRail.keys_of(tenant).include?(rail)

      { "rail" => rail }
    end

    def check_rule(rule, vms)
      id = rule["id"].to_s
      raise ArgumentError, "a rule needs an id" unless RULE_ID.match?(id)
      raise ArgumentError, "rule #{id} must be from #{FROM.join(', ')}" unless FROM.include?(rule["from"])
      raise ArgumentError, "rule #{id}'s reason is too long" if rule["reason"].to_s.length > AccessFile::REASON

      networks = InstanceFile.networks.keys
      values = { "id" => id, "from" => rule["from"] }
      case rule["from"]
      when "instance"
        raise ArgumentError, "rule #{id}'s source must be an instance's name" unless AccessFile::NAME.match?(rule["source"].to_s)
        raise ArgumentError, "rule #{id}'s source host must be a DNS name" unless AccessFile::HOST.match?(rule["source_host"].to_s)
        raise ArgumentError, "rule #{id}'s source network must be one of #{networks.join(', ')}" unless networks.include?(rule["source_network"])

        values.merge!(rule.slice("source", "source_host", "source_network"))
      when "network"
        sources = [ *networks, VpnNetwork::KEY ]
        raise ArgumentError, "rule #{id}'s source must be one of #{sources.join(', ')}" unless sources.include?(rule["source"])

        values["source"] = rule["source"]
      when "tenant"
        # From the tenant itself is never made here (TenantAccessRequest), but a migrated grant may be one, kept as it was.
        raise ArgumentError, "rule #{id}'s source must be a new tenant's name" unless TenantRail::KEY.match?(rule["source"].to_s)

        values["source"] = rule["source"]
      end
      values["reason"] = rule["reason"].to_s if rule["reason"].present?
      targets = Array(rule["targets"])
      raise ArgumentError, "rule #{id} needs at least one target" if targets.empty?

      values.merge("targets" => targets.map { check_target(_1, rule, vms) })
    end

    def check_target(target, rule, vms)
      id = target["id"].to_s
      raise ArgumentError, "rule #{rule['id']}'s targets need ids" unless TARGET_ID.match?(id)

      spec = vms.dig(target["vm"].to_s, "ports", target["port"].to_s) or raise ArgumentError, "target #{id} is #{target['vm']}'s #{target['port']}, which the file doesn't declare"
      values = { "id" => id, "vm" => target["vm"], "port" => target["port"] }
      return values unless rule["from"] == "internet"
      raise ArgumentError, "an internet target needs one port, not a range or list" unless spec["ports"].size == 1 && !spec["ports"].first.include?(":")
      raise ArgumentError, "target #{id}'s WAN port must be 1 to 65535" unless target["wan_port"].is_a?(Integer) && (1..65_535).cover?(target["wan_port"])

      values.merge("wan_port" => target["wan_port"])
    end

    # One way, to the rail right behind, and never from Public to Private (TenantRail::FRONT): modules/tenant_access refuses
    # the same in the plan.
    def check_opening(opening, vms)
      id = opening["id"].to_s
      raise ArgumentError, "an opening needs an id" unless OPENING_ID.match?(id)

      vms.dig(opening["vm"].to_s, "ports", opening["port"].to_s) or raise ArgumentError, "opening #{id} is #{opening['vm']}'s #{opening['port']}, which the file doesn't declare"
      behind = posture_of(vms.dig(opening["vm"], "rail"))
      raise ArgumentError, "opening #{id} must be from a rail of tenant #{tenant}'s" unless TenantRail.keys_of(tenant).include?(opening["from"])
      raise ArgumentError, "opening #{id} goes from #{posture_of(opening['from'])} to #{behind}, which no rail may" unless TenantRail::FRONT[behind] == posture_of(opening["from"])

      opening.slice("id", "from", "vm", "port")
    end

    def posture_of(rail) = rail && rail != tenant ? rail.split("/").last : @posture

    # The posture's limits (AccessPosture, ADR 0024), by the rail that each target is on: modules/tenant_access refuses the
    # same in the plan.
    def check_posture(rules, vms)
      rules.flat_map { |rule| rule["targets"].map { |target| [ vms.dig(target["vm"], "rail"), rule ] } }.uniq.group_by(&:first).each do |rail, found|
        posture = posture_of(rail)
        next if posture.nil?

        refused = AccessPosture.refused(posture, found.map(&:last))
        raise ArgumentError, "tenant #{rail || tenant} is #{posture}, which #{AccessPosture.limit(posture)}: #{refused.map { _1['id'] }.join(', ')}" if refused.any?
      end
    end

    def check_egress(egress)
      raise ArgumentError, "an egress rule needs an id" unless EGRESS_ID.match?(egress["id"].to_s)
      raise ArgumentError, "#{egress['alias'].inspect} isn't an OPNsense alias name" unless AccessFile::ALIAS.match?(egress["alias"].to_s) && !egress["alias"].start_with?("opw_") && !AccessFile::NOT_ALIASES.match?(egress["alias"])
      raise ArgumentError, "egress #{egress['id']}'s ports must be a port or a range, such as 443 or 8000:8010" unless port?(egress["ports"].to_s)
      raise ArgumentError, "egress #{egress['id']}'s protocol must be #{AccessFile::PROTOCOLS.join(', ')}" unless AccessFile::PROTOCOLS.include?(egress["protocol"])
      raise ArgumentError, "egress #{egress['id']}'s reason is too long" if egress["reason"].to_s.length > AccessFile::REASON

      egress.slice("id", "alias", "ports", "protocol").merge(egress["reason"].present? ? { "reason" => egress["reason"].to_s } : {}).merge(check_rail("egress #{egress['id']}", egress["rail"]))
    end

    def check_moved(moved)
      from, to = moved.values_at("from", "to").map(&:to_s)
      raise ArgumentError, "a moved block goes from an access file's object to this file's" unless ADDRESS.match?(from) && ADDRESS.match?(to) && to.start_with?("module.#{self.class.module_name(tenant)}.")

      { "from" => from, "to" => to }
    end

    def port?(value) = self.class.port?(value)

    def quote(value) = value.to_s.to_json

    # A note, as an HCL string: quoted, its template sequences (${ and %{) escaped, so it's only ever text.
    # JSON's \b and \f aren't HCL escapes: those characters are written as \u0008 and \u000c (note strips them anyway).
    def text(value)
      quote(value).gsub(/\\(\\|b|f)/) { { "\\" => "\\\\", "b" => "\\u0008", "f" => "\\u000c" }.fetch(Regexp.last_match(1)) }.gsub("${", "$${").gsub("%{", "%%{")
    end

    def list(values) = "[#{values.map { quote(_1) }.join(', ')}]"

    def object(pairs) = "{ #{pairs.map { |k, v| "#{k} = #{v}" }.join(', ')} }"

    def aligned(pairs, indent:)
      width = pairs.map { _1.first.length }.max
      pairs.map { |key, value| "#{' ' * indent}#{key.ljust(width)} = #{value}" }.join("\n")
    end
  end
end
