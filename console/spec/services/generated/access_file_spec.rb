require "rails_helper"

# An instance's access file (ACCESS-POLICIES, ADR 0016): the module call terraform fmt leaves as it is, and every value
# checked before it reaches HCL.
RSpec.describe Generated::AccessFile do
  let(:state) do
    { "network" => "protected", "host" => "fleet-vm.hostilecity.net",
      "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" }, "agent-api" => { "ports" => [ "443" ], "protocol" => "TCP" } },
      "grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "instance", "source" => "ci", "source_host" => "ci-vm.hostilecity.net", "source_network" => "private", "reason" => "tests" },
                    { "id" => "g000002", "exposure" => "agent-api", "from" => "network", "source" => "public" },
                    { "id" => "g000003", "exposure" => "agent-api", "from" => "internet", "wan_port" => 8443 } ],
      "egress" => [ { "id" => "e000001", "alias" => "fastly_public", "ports" => "443", "protocol" => "TCP" } ] }
  end

  def file(changes = {}) = described_class.new(name: "fleet", state: state.merge(changes))

  it "renders the module call, aligned as terraform fmt aligns it, under the generated header" do
    expect(file.path).to eq("tf-config/projects/network/access_fleet.tf")
    expect(file.declarations).to eq([ [ "module", "access_fleet" ] ])
    expect(Generated::Header.state(file.content)).to eq(:intact)
    expect(file.body).to eq(<<~HCL)
      module "access_fleet" {
        source        = "../../modules/access"
        name          = "fleet"
        host          = "fleet-vm.hostilecity.net"
        host_alias    = "opw_fleet_2740ea"
        network       = "protected"
        interfaces    = var.network_interfaces
        wan_interface = var.wan_interface

        exposures = {
          "agent-api" = { alias = "opw_fleet_agent_api_4a36cd", ports = ["443"], protocol = "TCP" }
          "postgres"  = { alias = "opw_fleet_postgres_964852", ports = ["5432"], protocol = "TCP" }
        }

        grants = [
          { id = "g000001", exposure = "postgres", from = "instance", source = "ci", source_host = "ci-vm.hostilecity.net", source_alias = "opw_fleet_g000001_90b94c", source_network = "private" },
          { id = "g000002", exposure = "agent-api", from = "network", source = "public" },
          { id = "g000003", exposure = "agent-api", from = "internet", wan_port = 8443 },
        ]

        egress = [
          { id = "e000001", alias = "fastly_public", ports = "443", protocol = "TCP" },
        ]
      }
    HCL
    expect(file("exposures" => {}, "grants" => [], "egress" => []).then { [ _1.empty?, _1.body.include?("exposures = {}"), _1.body.include?("grants = []") ] }).to eq([ true, true, true ])
  end

  it "names aliases opw_, short enough for OPNsense, always with a hash of the kind and parts, so two never collide (R153-3)" do
    expect(described_class.alias_name("host", "fleet")).to eq("opw_fleet_2740ea")
    expect(described_class.alias_name("host", "web-db")).not_to eq(described_class.alias_name("port", "web", "db"))
    long = described_class.alias_name("port", "a-very-long-instance-name", "an-exposure-name")
    expect(long).to match(/\Aopw_a_very_long_instance_[0-9a-f]{6}\z/)
    expect(long.length).to be <= 31
    expect(described_class.alias_name("port", "a-very-long-instance-name", "another-exposure")).not_to eq(long)
    expect(described_class.new_id("g")).to match(/\Ag[0-9a-f]{6}\z/)
  end

  it "refuses anything that isn't a value it knows" do
    {
      { "network" => "dmz" } => "network must be one of public, protected, private, tenant",
      { "host" => "not a host" } => "host must be a DNS name",
      { "exposures" => [] } => "exposures must be a mapping",
      { "exposures" => { "Bad Name" => {} }, "grants" => [] } => "\"Bad Name\" isn't an exposure name",
      { "exposures" => { "web" => { "ports" => [ "0" ], "protocol" => "TCP" } }, "grants" => [] } => "web needs ports",
      { "exposures" => { "web" => { "ports" => [ "90:80" ], "protocol" => "TCP" } }, "grants" => [] } => "web needs ports",
      { "exposures" => { "web" => { "ports" => [ "80" ], "protocol" => "ICMP" } }, "grants" => [] } => "web's protocol must be TCP, UDP, TCP/UDP",
      { "grants" => [ { "id" => "x", "exposure" => "postgres", "from" => "network", "source" => "public" } ] } => "a grant needs an id",
      { "grants" => [ { "id" => "g000009", "exposure" => "web", "from" => "network", "source" => "public" } ] } => "grant g000009 is for \"web\", which isn't exposed",
      { "grants" => [ { "id" => "g000009", "exposure" => "postgres", "from" => "moon" } ] } => "grant g000009 must be from instance, network, tenant, internet",
      { "grants" => [ { "id" => "g000009", "exposure" => "postgres", "from" => "tenant", "source" => "Bad Name" } ] } => "grant g000009's source must be a new tenant's name",
      { "tenant" => "fleet" } => "an instance in a tenant names its tenant, and only such an instance does",
      { "network" => "tenant" } => "an instance in a tenant names its tenant, and only such an instance does",
      { "network" => "tenant", "tenant" => "Bad Name" } => "tenant must be a new tenant's name",
      { "grants" => [ { "id" => "g000009", "exposure" => "postgres", "from" => "network", "source" => "public", "reason" => "x" * 201 } ] } => "grant g000009's reason is too long",
      { "grants" => [ { "id" => "g000009", "exposure" => "postgres", "from" => "instance", "source" => "Bad" } ] } => "grant g000009's source must be an instance name",
      { "grants" => [ { "id" => "g000009", "exposure" => "postgres", "from" => "instance", "source" => "ci", "source_host" => "x" } ] } => "grant g000009's source host must be a DNS name",
      { "grants" => [ { "id" => "g000009", "exposure" => "postgres", "from" => "instance", "source" => "ci", "source_host" => "ci.lan", "source_network" => "x" } ] } => "grant g000009's source network",
      { "grants" => [ { "id" => "g000009", "exposure" => "postgres", "from" => "network", "source" => "dmz" } ] } => "grant g000009's source must be one of",
      { "grants" => [ { "id" => "g000009", "exposure" => "postgres", "from" => "internet", "wan_port" => 70_000 } ] } => "grant g000009's WAN port must be 1 to 65535",
      { "exposures" => { "web" => { "ports" => [ "80", "443" ], "protocol" => "TCP" } }, "grants" => [ { "id" => "g000009", "exposure" => "web", "from" => "internet", "wan_port" => 80 } ] } => "an internet grant needs one port",
      { "egress" => [ { "id" => "g000001", "alias" => "x", "ports" => "443", "protocol" => "TCP" } ] } => "an egress grant needs an id",
      { "egress" => [ { "id" => "e000009", "alias" => "opw_mine", "ports" => "443", "protocol" => "TCP" } ] } => "\"opw_mine\" isn't an OPNsense alias name",
      { "egress" => [ { "id" => "e000009", "alias" => "any", "ports" => "443", "protocol" => "TCP" } ] } => "\"any\" isn't an OPNsense alias name",
      { "egress" => [ { "id" => "e000009", "alias" => "opt2ip", "ports" => "443", "protocol" => "TCP" } ] } => "\"opt2ip\" isn't an OPNsense alias name",
      { "egress" => [ { "id" => "e000009", "alias" => "fastly", "ports" => "nope", "protocol" => "TCP" } ] } => "egress e000009's ports must be a port or a range",
      { "egress" => [ { "id" => "e000009", "alias" => "fastly", "ports" => "443", "protocol" => "GRE" } ] } => "egress e000009's protocol",
      { "egress" => [ { "id" => "e000009", "alias" => "fastly", "ports" => "443", "protocol" => "TCP", "reason" => "x" * 201 } ] } => "egress e000009's reason is too long",
      { "egress" => [ { "id" => "e000001", "alias" => "fastly", "ports" => "443", "protocol" => "TCP" }, { "id" => "e000001", "alias" => "other", "ports" => "80", "protocol" => "TCP" } ] } => "an id is used twice"
    }.each do |changes, message|
      expect { file(changes) }.to raise_error(ArgumentError, /#{Regexp.escape(message)}/), changes.inspect
    end
    expect { described_class.new(name: "Bad", state:) }.to raise_error(ArgumentError, "name must be a lowercase DNS label")
  end

  it "writes a VM in a tenant with its tenant, and a grant from a tenant, reading the network project's tenant_access (ACCESS-SEGMENTS)" do
    tenant = state.merge("network" => "tenant", "tenant" => "fleet",
                         "grants" => [ { "id" => "g000002", "exposure" => "postgres", "from" => "tenant", "source" => "shadetree", "reason" => "app" } ])
    file = described_class.new(name: "fleet", state: tenant)
    expect(file.state).to include("network" => "tenant", "tenant" => "fleet")
    expect(file.body).to include(%(  network       = "tenant"\n  tenant        = "fleet"\n  interfaces    = var.network_interfaces\n  wan_interface = var.wan_interface\n  tenants       = local.tenant_access\n),
                                 %({ id = "g000002", exposure = "postgres", from = "tenant", source = "shadetree" }))
    legacy = described_class.new(name: "fleet", state:)
    expect(legacy.state).not_to have_key("tenant")
    expect(legacy.body).not_to include("tenant")
    grant = described_class.new(name: "fleet", state: state.merge("grants" => [ { "id" => "g000003", "exposure" => "postgres", "from" => "tenant", "source" => "shadetree" } ]))
    expect(grant.body).to include("tenants       = local.tenant_access")
  end

  it "refuses grants the VM's tenant's posture refuses, given or read from its tenant (review of #230)" do
    tenant_state = { "network" => "tenant", "tenant" => "fleet", "host" => "fleet-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } },
                     "grants" => [ { "id" => "g000004", "exposure" => "postgres", "from" => "internet", "wan_port" => 8443 } ], "egress" => [] }
    expect { described_class.new(name: "fleet", state: tenant_state, posture: "protected") }.to raise_error(ArgumentError, "an instance in a protected tenant takes no grants from the internet: g000004")
    expect(described_class.new(name: "fleet", state: tenant_state, posture: "public").state["grants"].size).to eq(1)
    expect(described_class.new(name: "fleet", state: tenant_state).state["grants"].size).to eq(1) # no tenant row: nothing to read
    new_tenant!("fleet", posture: "private", vlan_id: 2901, subnet: "10.29.192.0/28", state: "ready", interface_identifier: "opt9")
    expect { described_class.new(name: "fleet", state: tenant_state) }.to raise_error(ArgumentError, "an instance in a private tenant takes grants only from protected tenants: g000004")
  end

  it "takes grants into a private tenant from protected tenants only, refusing the rest rather than dropping them (ADR 0024)" do
    new_tenant!("fleet", posture: "private", vlan_id: 2901, subnet: "10.29.192.0/28", state: "ready", interface_identifier: "opt9")
    new_tenant!("shadetree", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt10")
    new_tenant!("lb", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt11")
    grant = ->(id, from, **more) { { "id" => id, "exposure" => "postgres", "from" => from, **more.stringify_keys } }
    state = ->(grants) { { "network" => "tenant", "tenant" => "fleet", "host" => "fleet-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } }, "grants" => grants, "egress" => [] } }
    expect(described_class.new(name: "fleet", state: state.([ grant.("g000001", "tenant", source: "shadetree") ])).state["grants"].size).to eq(1)
    refused = [ grant.("g000001", "tenant", source: "shadetree"), grant.("g000002", "tenant", source: "lb"), grant.("g000003", "network", source: "protected"),
                grant.("g000005", "instance", source: "ci", source_host: "ci-vm.hostilecity.net", source_network: "protected") ]
    expect { described_class.new(name: "fleet", state: state.(refused)) }.to raise_error(ArgumentError, "an instance in a private tenant takes grants only from protected tenants: g000002, g000003, g000005")
  end
end
