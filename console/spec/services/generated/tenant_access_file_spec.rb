require "rails_helper"

# A tenant's access file (ACCESS-PORTS, ADR 0016 as amended): the module call terraform fmt leaves as it is, with a
# migration's moved blocks, and every value checked before it reaches HCL.
RSpec.describe Generated::TenantAccessFile do
  let(:state) do
    { "tenant" => "shadetree",
      "vms" => { "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" },
                                                                                                "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } },
                 "prod-shadetree" => { "host" => "prod-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
      "rules" => [ { "id" => "r000001", "from" => "instance", "source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected", "reason" => "Cloudflare tunnel",
                     "targets" => [ { "id" => "g7554d1", "vm" => "stg-shadetree", "port" => "https" }, { "id" => "t000002", "vm" => "prod-shadetree", "port" => "https" } ] },
                   { "id" => "r000002", "from" => "tenant", "source" => "fleet", "targets" => [ { "id" => "t000003", "vm" => "stg-shadetree", "port" => "postgres" } ] },
                   { "id" => "r000003", "from" => "network", "source" => "public", "targets" => [ { "id" => "t000004", "vm" => "prod-shadetree", "port" => "https" } ] },
                   { "id" => "r000004", "from" => "internet", "targets" => [ { "id" => "t000005", "vm" => "stg-shadetree", "port" => "https", "wan_port" => 8443 } ] } ],
      "egress" => [ { "id" => "e28b23c", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP", "reason" => "Errors" } ],
      "moved" => [ { "from" => "module.access_stg-shadetree.opnsense_firewall_alias.host", "to" => 'module.access_tenant_shadetree.opnsense_firewall_alias.hosts["stg-shadetree"]' },
                   { "from" => 'module.access_stg-shadetree.opnsense_firewall_filter.instance_grants["g7554d1"]', "to" => 'module.access_tenant_shadetree.opnsense_firewall_filter.targets["g7554d1"]' } ] }
  end

  before { new_tenant!("shadetree", posture: "public") }

  def file(changes = {}) = described_class.new(tenant: "shadetree", state: state.merge(changes))

  it "renders the module call, aligned as terraform fmt aligns it, under the generated header, with the moved blocks after it" do
    expect(file.path).to eq("tf-config/projects/network/access_tenant_shadetree.tf")
    expect(file.name).to eq("shadetree")
    expect(file.declarations).to eq([ [ "module", "access_tenant_shadetree" ] ])
    expect(Generated::Header.state(file.content)).to eq(:intact)
    expect(file.body).to eq(<<~HCL)
      module "access_tenant_shadetree" {
        source        = "../../modules/tenant_access"
        tenant        = "shadetree"
        tenants       = local.tenant_access
        interfaces    = var.network_interfaces
        wan_interface = var.wan_interface

        vms = {
          "prod-shadetree" = { host = "prod-shadetree-vm.hostilecity.net", host_alias = "opw_prod_shadetree_33e146", ports = { "https" = { alias = "opw_prod_shadetree_https_6070b3", ports = ["443"], protocol = "TCP" } } }
          "stg-shadetree"  = { host = "stg-shadetree-vm.hostilecity.net", host_alias = "opw_stg_shadetree_2bca4a", ports = { "https" = { alias = "opw_stg_shadetree_https_f41029", ports = ["443"], protocol = "TCP" }, "postgres" = { alias = "opw_stg_shadetree_postgr_c611de", ports = ["5432"], protocol = "TCP" } } }
        }

        rules = [
          { id = "r000001", from = "instance", note = "Cloudflare tunnel", source = "lb", source_host = "lb.hostilecity.net", source_network = "protected", targets = [{ id = "g7554d1", vm = "stg-shadetree", port = "https", source_alias = "opw_stg_shadetree_g7554d_03713f" }, { id = "t000002", vm = "prod-shadetree", port = "https", source_alias = "opw_prod_shadetree_t0000_5ec25f" }] },
          { id = "r000002", from = "tenant", source = "fleet", targets = [{ id = "t000003", vm = "stg-shadetree", port = "postgres" }] },
          { id = "r000003", from = "network", source = "public", targets = [{ id = "t000004", vm = "prod-shadetree", port = "https" }] },
          { id = "r000004", from = "internet", targets = [{ id = "t000005", vm = "stg-shadetree", port = "https", wan_port = 8443 }] },
        ]

        egress = [
          { id = "e28b23c", alias = "Sentry", ports = "443", protocol = "TCP", note = "Errors" },
        ]
      }

      moved {
        from = module.access_stg-shadetree.opnsense_firewall_alias.host
        to   = module.access_tenant_shadetree.opnsense_firewall_alias.hosts["stg-shadetree"]
      }

      moved {
        from = module.access_stg-shadetree.opnsense_firewall_filter.instance_grants["g7554d1"]
        to   = module.access_tenant_shadetree.opnsense_firewall_filter.targets["g7554d1"]
      }
    HCL
    expect(file.targets.map { |rule, target| [ rule["id"], target["id"] ] }.first(2)).to eq([ %w[r000001 g7554d1], %w[r000001 t000002] ])
    empty = file("vms" => {}, "rules" => [], "egress" => [], "moved" => [])
    expect([ empty.empty?, empty.body.include?("vms = {}"), empty.body.include?("rules = []"), empty.body.include?("egress = []"), empty.body.include?("moved") ]).to eq([ true, true, true, true, false ])
    expect(file("vms" => { "lb" => { "host" => "lb.hostilecity.net" } }, "rules" => []).body).to include(%("lb" = { host = "lb.hostilecity.net", host_alias = "opw_lb_852575", ports = {} }))
  end

  it "writes a note into the file, so a note's edit changes the file, and never as a template" do
    noted = file("rules" => [ state["rules"].first.merge("reason" => %(say "${var.x}" and %{if}\\)) ], "egress" => [], "moved" => [])
    expect(noted.body).to include(%(note = "say \\"$${var.x}\\" and %%{if}\\\\"))
    expect(file.content).not_to eq(file("rules" => state["rules"].map { _1.merge("reason" => "other") }).content)
    # JSON's \b and \f aren't HCL escapes: a note holding them (from before notes were cleaned) is written as \u0008, \u000c.
    raw = file("rules" => [ state["rules"].first.merge("reason" => "a\bb\fc\\b") ], "egress" => [], "moved" => []).body[/note = "[^\n]*?", source/]
    expect(raw).to eq(%(note = "a\\u0008b\\u000cc\\\\b", source))
    expect(raw).not_to match(/(?<!\\)\\[bf]/)
    expect(described_class.note(" a\bb\fc\n\td\u0000e#{'x' * 300}")).to eq("abc de#{'x' * 194}")
  end

  it "keeps the same alias names the VMs' own files had (AccessFile.alias_name), so a migrated object keeps its name" do
    expect(described_class.host_alias("stg-shadetree")).to eq(Generated::AccessFile.alias_name("host", "stg-shadetree"))
    expect(described_class.port_alias("stg-shadetree", "https")).to eq("opw_stg_shadetree_https_f41029") # main's access_stg-shadetree.tf
    expect(described_class.source_alias("stg-shadetree", "g7554d1")).to eq("opw_stg_shadetree_g7554d_03713f")
    expect(described_class.new_id("r")).to match(described_class::RULE_ID)
    expect(described_class::PATH.match("tf-config/projects/network/access_tenant_shadetree.tf")[:tenant]).to eq("shadetree")
    expect(described_class::PATH.match?("tf-config/projects/network/access_stg-shadetree.tf")).to be(false)
  end

  it "writes a note with any number of $ or % before a brace as Infra CI's terraform test reads back as text" do
    test = Rails.root.join("../tf-config/modules/tenant_access/tests/plan.tftest.hcl").read[/^run "notes_are_text".*/m]
    notes = [ "${x} %{x}", "$${x} %%{x}", "$$${x} %%%{x}", "%${x} $%{x} \\${x}" ]
    written = notes.map { |note| file("rules" => [], "egress" => [ state["egress"].first.merge("reason" => note) ], "moved" => []).body[/note = "[^\n]*"/] }
    expect(test.scan(/note = "[^\n]*"/)).to eq(written)
  end

  it "matches the rendered copy Infra CI checks with terraform fmt and validate (tf-config/test-tenant-access/example)" do
    fixture = Rails.root.join("../tf-config/test-tenant-access/example/access_tenant_shadetree.tf")
    expect(fixture.read).to eq(file.content), "render it again: File.write(fixture, file.content) from this spec's state"
    expect(Rails.root.join("../.github/actions/terraform/action.yml").read).to include("tf-config/test-tenant-access/*/")
    variables = Rails.root.join("../tf-config/modules/tenant_access/variables.tf").read.scan(/^variable "(\w+)"/).flatten
    expect(file.body[/\Amodule.*?^}/m].scan(/^  (\w+) +=/).flatten - [ "source" ]).to all(be_in(variables))
  end

  # What a later step writes, and this one reads (TENANT-RAILS, ADR 0026).
  describe "an instance and an outbound rule on another rail" do
    let(:railed) do
      { "vms" => { "db" => { "host" => "db.example.net", "rail" => "shadetree/private", "ports" => { "pg" => { "ports" => [ "5432" ], "protocol" => "TCP" } } },
                   "web" => { "host" => "web.example.net", "rail" => "shadetree", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
        "rules" => [ { "id" => "r000001", "from" => "internet", "targets" => [ { "id" => "t000001", "vm" => "web", "port" => "https", "wan_port" => 8443 } ] },
                     { "id" => "r000002", "from" => "tenant", "source" => "fleet", "targets" => [ { "id" => "t000002", "vm" => "db", "port" => "pg" } ] } ],
        "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP", "rail" => "shadetree/private" } ], "moved" => [] }
    end

    before { new_tenant!("fleet") }

    it "is written with its rail, and none for the network with the tenant's name" do
      expect(file(railed).body).to include('"db"  = { rail = "shadetree/private", host = "db.example.net"', '"web" = { host = "web.example.net"', '{ id = "e000001", rail = "shadetree/private", alias = "Sentry"')
      expect(described_class.new(tenant: "shadetree", state: file(railed).state).content).to eq(file(railed).content)
    end

    it "is limited by its own rail's posture, one target at a time" do
      to_db = railed["rules"].first.merge("targets" => [ { "id" => "t000003", "vm" => "db", "port" => "pg", "wan_port" => 9443 } ])
      expect { file(railed.merge("rules" => [ to_db ])) }.to raise_error(ArgumentError, %r{\Atenant shadetree/private is private, .*: r000001\z})
      new_tenant!("lb", posture: "public")
      from_public = railed["rules"].last.merge("source" => "lb")
      expect { file(railed.merge("rules" => [ from_public ])) }.to raise_error(ArgumentError, /is private/)
      expect { file(railed.merge("rules" => [ from_public.merge("targets" => [ { "id" => "t000004", "vm" => "web", "port" => "https" } ]) ])) }.not_to raise_error
    end

    it "is refused on a rail that isn't the tenant's" do
      expect { file(railed.deep_merge("vms" => { "db" => { "rail" => "fleet/private" } })) }.to raise_error(ArgumentError, "db's rail must be one of tenant shadetree's")
      expect { file(railed.merge("egress" => [ railed["egress"].first.merge("rail" => "shadetree/dmz") ])) }.to raise_error(ArgumentError, /egress e000001's rail/)
    end

    it "takes a rule from another tenant's rail" do
      rail = TenantRail.create!(tenant: Tenant.find_by!(key: "fleet"), key: "fleet/private", posture: "private", vlan_id: 2950, subnet: "10.29.200.0/28", state: "ready")
      from = railed["rules"].last.merge("source" => rail.key, "targets" => [ { "id" => "t000004", "vm" => "web", "port" => "https" } ])
      expect(file(railed.merge("rules" => [ from ])).body).to include('source = "fleet/private"')
    end
  end

  it "refuses anything that isn't a value it knows" do
    rule = state["rules"].first
    target = rule["targets"].first
    bad = {
      "tenant must be a new tenant's name" => -> { described_class.new(tenant: "legacy/fleet", state:) },
      "the file is tenant shadetree's, not \"fleet\"'s" => -> { file("tenant" => "fleet") },
      "vms must be a mapping" => -> { file("vms" => []) },
      "\"Bad\" isn't an instance's name" => -> { file("vms" => { "Bad" => { "host" => "x.example.net" } }) },
      "lb's host must be a DNS name" => -> { file("vms" => { "lb" => { "host" => "nope" } }, "rules" => []) },
      "lb's ports must be a mapping" => -> { file("vms" => { "lb" => { "host" => "lb.example.net", "ports" => [] } }, "rules" => []) },
      "\"Web\" isn't a port's name: lowercase letters, digits and -" => -> { file("vms" => { "lb" => { "host" => "lb.example.net", "ports" => { "Web" => {} } } }, "rules" => []) },
      "lb's web needs ports, such as 5432 or 8000:8010" => -> { file("vms" => { "lb" => { "host" => "lb.example.net", "ports" => { "web" => { "ports" => [ "0" ], "protocol" => "TCP" } } } }, "rules" => []) },
      "lb's web's protocol must be TCP, UDP, TCP/UDP" => -> { file("vms" => { "lb" => { "host" => "lb.example.net", "ports" => { "web" => { "ports" => [ "80" ], "protocol" => "ICMP" } } } }, "rules" => []) },
      "a rule needs an id" => -> { file("rules" => [ rule.merge("id" => "x") ]) },
      "rule r000001 must be from instance, network, tenant, internet" => -> { file("rules" => [ rule.merge("from" => "moon") ]) },
      "rule r000001's reason is too long" => -> { file("rules" => [ rule.merge("reason" => "x" * 201) ]) },
      "rule r000001's source must be an instance's name" => -> { file("rules" => [ rule.merge("source" => "LB") ]) },
      "rule r000001's source host must be a DNS name" => -> { file("rules" => [ rule.merge("source_host" => "lb") ]) },
      "rule r000001's source network must be one of public, protected, private" => -> { file("rules" => [ rule.merge("source_network" => "moon") ]) },
      "rule r000003's source must be one of public, protected, private, vpn" => -> { file("rules" => [ state["rules"][2].merge("source" => "moon") ]) },
      "rule r000002's source must be a new tenant's name" => -> { file("rules" => [ state["rules"][1].merge("source" => "legacy/fleet") ]) },
      "rule r000001 needs at least one target" => -> { file("rules" => [ rule.merge("targets" => []) ]) },
      "rule r000001's targets need ids" => -> { file("rules" => [ rule.merge("targets" => [ target.merge("id" => "g1") ]) ]) },
      "target g7554d1 is stg-shadetree's metrics, which the file doesn't declare" => -> { file("rules" => [ rule.merge("targets" => [ target.merge("port" => "metrics") ]) ]) },
      "target t000005's WAN port must be 1 to 65535" => -> { file("rules" => [ state["rules"][3].merge("targets" => [ state["rules"][3]["targets"].first.merge("wan_port" => "8443") ]) ]) },
      "an internet target needs one port, not a range or list" =>
        -> { file("vms" => state["vms"].merge("stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443", "8443" ], "protocol" => "TCP" } } }), "rules" => [ state["rules"][3] ]) },
      "an id is used twice" => -> { file("rules" => [ rule, state["rules"][1].merge("id" => "r000001") ]) },
      "a source has one rule in a tenant" => -> { file("rules" => [ rule, rule.merge("id" => "r000009", "targets" => [ target.merge("id" => "t000009") ]) ]) },
      "a WAN port is used twice" => -> { file("rules" => [ state["rules"][3].merge("targets" => [ state["rules"][3]["targets"].first, { "id" => "t000006", "vm" => "prod-shadetree", "port" => "https", "wan_port" => 8443 } ]) ]) },
      "an egress rule needs an id" => -> { file("egress" => [ state["egress"].first.merge("id" => "g000001") ]) },
      "\"opw_x\" isn't an OPNsense alias name" => -> { file("egress" => [ state["egress"].first.merge("alias" => "opw_x") ]) },
      "egress e28b23c's ports must be a port or a range, such as 443 or 8000:8010" => -> { file("egress" => [ state["egress"].first.merge("ports" => "x") ]) },
      "egress e28b23c's protocol must be TCP, UDP, TCP/UDP" => -> { file("egress" => [ state["egress"].first.merge("protocol" => "x") ]) },
      "egress e28b23c's reason is too long" => -> { file("egress" => [ state["egress"].first.merge("reason" => "x" * 201) ]) },
      "a moved block goes from an access file's object to this file's" => -> { file("moved" => [ { "from" => "module.x.y", "to" => "module.access_tenant_shadetree.opnsense_firewall_alias.host" } ]) }
    }
    bad.each { |message, make| expect(&make).to raise_error(ArgumentError, message) }
    expect { file("moved" => [ { "from" => "module.access_lb.opnsense_firewall_alias.host", "to" => "module.access_tenant_fleet.opnsense_firewall_alias.hosts[\"lb\"]" } ]) }
      .to raise_error(ArgumentError, /moved block/)
  end

  it "refuses the rules the tenant's posture refuses (ADR 0024), with the posture of its row by default" do
    expect { described_class.new(tenant: "shadetree", state:, posture: "protected") }.to raise_error(ArgumentError, "tenant shadetree is protected, which takes no grants from the internet: r000004")
    expect(file.state["rules"].size).to eq(4) # its row: public
    expect(described_class.new(tenant: "nobody", state: state.merge("tenant" => "nobody", "moved" => [])).state["rules"].size).to eq(4) # no row, no posture to check
    own = file("rules" => [ state["rules"][1].merge("source" => "shadetree") ])
    expect(own.state["rules"].sole["source"]).to eq("shadetree") # a migrated grant from its own tenant stays, never made here (TenantAccessRequest)
  end
end
