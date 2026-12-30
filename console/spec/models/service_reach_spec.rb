require "rails_helper"

# What a service must reach out of its tenant (SERVICE-REACH, FR-4.1, FR-6.5), against the tenant's rules on main, the aliases of
# the last sync and its posture.
RSpec.describe ServiceReach do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:operator) { create_operator! }

  def create_operator! = Operator.find_by(email: "operator@example.com") || Operator.create!(email: "operator@example.com", name: "Op", google_uid: "g-op")

  def aliases!(*names) = names.each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }

  def allow!(tenant, *rules, port: "443", protocol: "TCP", state: "applied", **files)
    egress = rules.each_with_index.map { |name, i| { "id" => format("e%06x", i + 1), "alias" => name, "ports" => port, "protocol" => protocol } }
    access!(tenant, { "tenant" => tenant, "vms" => {}, "rules" => [], "egress" => egress }.merge(files.stringify_keys), state:)
  end

  def access!(tenant, values, state: "applied")
    change = ChangeRequest.new(root: "network", kind: "access", title: "Change tenant #{tenant}'s rules", state:, files: [ { "tenant_access" => { "tenant" => tenant, "state" => values } } ],
                               merge_sha: ("a" * 40 if state == "applied"), merged_at: (Time.current if state == "applied"), **ChangeRequest.requested_by(operator))
    change.target_path = Generated::TenantAccessFile.path_for(tenant)
    change.tap { _1.save!(validate: false) }
  end

  def reach(tenant, services, **) = described_class.new(tenant: Tenant.by_key(tenant), catalog:, services:, **)

  def said(found, rows = found.needed) = rows.map { [ _1.to, "#{_1.port} #{_1.protocol}", _1.state, _1.alias_name ] }

  POSTGRES = { "docker" => {}, "postgres" => {}, "backup_agent" => { "method" => "pg_dump" } }.freeze

  before { %w[shop:protected web:public vault:private].each { |spec| spec.split(":").then { |name, posture| new_tenant!(name, posture:, root_written: true, interface_identifier: "opt8") } } }

  it "lists each destination once, by what the tenant's rules let through and what OPNsense has an alias for" do
    aliases!("Debian", "docker_hub", "CloudFront", "Docker_apt")
    allow!("shop", "Debian", port: "80")
    found = reach("shop", POSTGRES)
    expect(said(found)).to eq([ [ "Debian", "80 TCP", :in_place, "Debian" ], [ "Docker's packages", "443 TCP", :missing, "Docker_apt" ], [ "Docker Hub", "443 TCP", :missing, "docker_hub" ],
                                [ "Docker Hub's downloads", "443 TCP", :missing, "CloudFront" ], [ "Google storage", "443 TCP", :no_alias, "Google_APIS" ] ])
    expect(found.open.to_h { [ _1.to, found.why(_1) ] }).to include("Docker Hub" => "To find PostgreSQL's image", "Google storage" => "For backups")
    expect(found.open.map { found.ticked?(_1) }).to eq([ true, true, true, false ])
    OpnsenseAlias.create!(name: "Google_IPv4_Ranges", alias_type: "network", seen_at: Time.current)
    expect(said(reach("shop", POSTGRES)).last).to eq([ "Google storage", "443 TCP", :missing, "Google_IPv4_Ranges" ])
  end

  it "follows the choices, the system and what each service adds" do
    aliases!("Debian", "Docker_apt", "Docker_Hub", "CloudFront")
    docker = reach("shop", { "docker" => {} })
    expect(docker.needed.map { [ _1.to, docker.required?(_1), docker.ticked?(_1) ] }).to eq([ [ "Debian", true, true ], [ "Docker's packages", true, true ], [ "Docker Hub", false, false ], [ "Docker Hub's downloads", false, false ] ])
    expect(docker.why(docker.needed.third)).to eq("For images you run later")
    expect(reach("shop", POSTGRES.except("backup_agent")).needed.map(&:to)).not_to include("Google storage")
    ubuntu = reach("shop", POSTGRES.merge("backup_agent" => { "method" => "pgbackrest" }), family: "ubuntu2604")
    expect(ubuntu.needed.map(&:to)).to start_with("Ubuntu", "Docker's packages").and end_with("Google storage", "Debian") # pgBackRest's image is Debian's
    expect(ubuntu.needed.first.hosts).to eq(%w[archive.ubuntu.com security.ubuntu.com])
  end

  it "shows a public tenant only what its posture doesn't give, and a legacy one nothing" do
    aliases!("Cloudflare")
    services = catalog.entries.keys - %w[fleet_agent cloudflare_tunnel]
    expect(reach("web", services.index_with { { "method" => "pgbackrest" } }).open).to be_empty
    expect(said(nil, reach("web", { "cloudflare_tunnel" => {} }).open)).to eq([ [ "Cloudflare", "7844 TCP/UDP", :missing, "Cloudflare" ] ])
    expect(described_class.new(tenant: Tenant.by_key("legacy/fleet"), catalog:, services: POSTGRES).rows).to be_empty
    expect(described_class.new(tenant: Tenant.by_key("shop"), catalog: nil, services: POSTGRES).rows).to be_empty
    allow!("web", "Cloudflare", port: "7844") # TCP alone isn't both
    expect(reach("web", { "cloudflare_tunnel" => {} }).open.size).to eq(1)
    allow!("web", "cloudflare", port: "7000:8000", protocol: "TCP/UDP")
    expect(reach("web", { "cloudflare_tunnel" => {} }).open).to be_empty
  end

  it "says what a runner's jobs need where only rules let anything out" do
    expect(reach("vault", { "github_runner" => {} }).notes).to eq([ "Jobs need more of GitHub than an alias can hold. A public tenant suits it better." ])
    expect(reach("web", { "github_runner" => {} }).notes).to be_empty
  end

  describe "the change's files" do
    before { aliases!("Debian", "Docker_apt", "Docker_Hub", "CloudFront", "Backups") }

    def parts(form, services = POSTGRES, tenant: "shop") = reach(tenant, services, form:).change_parts

    it "adds a rule for each that is ticked, or whose alias is chosen, to what main has, and says them all" do
      allow!("shop", "Debian", port: "80")
      files, record = parts({ "docker-hub-443-tcp" => { "on" => "1" }, "docker-hub-s-downloads-443-tcp" => { "on" => "0" }, "google-storage-443-tcp" => { "alias" => "Backups" }, "debian-80-tcp" => { "on" => "1" }, "other" => { "on" => "1" } })
      state = files.sole["tenant_access"]["state"]
      expect(state["egress"].map { _1.values_at("alias", "ports", "protocol") }).to eq([ %w[Debian 80 TCP], %w[Docker_Hub 443 TCP], %w[Backups 443 TCP] ])
      expect(record["rules"].map { _1.except("id") }).to eq([ { "tenant" => "shop", "to" => "Docker Hub", "alias" => "Docker_Hub", "ports" => "443", "protocol" => "TCP" },
                                                              { "tenant" => "shop", "to" => "Google storage", "alias" => "Backups", "ports" => "443", "protocol" => "TCP" } ])
      expect(record["rules"].map { _1["id"] }).to eq(state["egress"].last(2).map { _1["id"] })
      expect(parts({})).to eq([ [], nil ])
      expect(parts({ "google-storage-443-tcp" => { "alias" => "Debian" } }).first.sole.dig("tenant_access", "state", "egress").last["alias"]).to eq("Debian") # on another port
      expect { parts({ "google-storage-443-tcp" => { "alias" => "Gone" } }) }.to raise_error(ArgumentError, "OPNsense has no alias Gone: make it there, then Sync now")
    end

    it "waits for another change of the tenant's rules, only for what the install needs" do
      open = allow!("shop", "Debian", state: "waiting_for_approval")
      found = reach("shop", POSTGRES)
      expect(found.busy).to have_attributes(change: open, tenant: have_attributes(key: "shop"))
      expect { parts({ "docker-hub-443-tcp" => { "on" => "1" } }) }.to raise_error(ArgumentError, "Change ##{open.id} for shop's rules is still open")
      open.update_columns(state: "applied", merge_sha: "a" * 40, merged_at: Time.current, files: [ { "tenant_access" => { "tenant" => "shop", "state" => { "tenant" => "shop", "vms" => {}, "rules" => [], "egress" => [
        { "id" => "e00000a", "alias" => "Debian", "ports" => "80", "protocol" => "TCP" }, { "id" => "e00000b", "alias" => "Docker_apt", "ports" => "443", "protocol" => "TCP" } ] } } } ])
      allow!("shop", "Debian", state: "proposing")
      expect(reach("shop", { "docker" => {} }).busy).to be_nil # only its images are left, for later
      expect(reach("vault", POSTGRES).busy).to be_nil
    end
  end

  describe "Fleet Security, on an instance here" do
    let!(:fleet) do
      new_tenant!("fleet", posture: "protected", root_written: true, interface_identifier: "opt9")
      Instance.create!(tenant: "fleet", name: "fleet-1", address: "module.fleet-1", in_git: true, in_state: true, network: "tenant", dns_name: "fleet-1.example.net", observed_at: Time.current)
    end

    def row(tenant = "shop") = reach(tenant, { "fleet_agent" => {} }).needed.find { _1.to == "Fleet Security" }

    before { Integration.new(provider: "fleet_cmdb", settings: { "url" => "https://FLEET-1.example.net", "dashboard_url" => "https://fleet.example.com" }).save!(validate: false) }

    it "is allowed in its own tenant, from this one, a public one too" do
      expect(row).to have_attributes(state: :by_hand, note: "fleet-1 doesn't expose port 443. Expose it first.")
      PortExposure.create!(instance: fleet, name: "https", ports: [ "443" ], protocol: "TCP")
      expect([ row, row("web") ]).to all(have_attributes(state: :missing, target: { "tenant" => "fleet", "vm" => "fleet-1", "port" => "https", "ports" => [ "443" ], "protocol" => "TCP" }))
      expect(row("fleet")).to have_attributes(state: :in_place)
      files, record = reach("shop", { "fleet_agent" => {} }, form: { row.key => { "on" => "1" } }).change_parts
      state = files.sole["tenant_access"]
      expect([ state["tenant"], state["state"]["rules"].sole.values_at("from", "source"), state["state"]["vms"].keys ]).to eq([ "fleet", %w[tenant shop], [ "fleet-1" ] ])
      expect(record["rules"]).to eq([ { "id" => state["state"]["rules"].sole["targets"].sole["id"], "tenant" => "fleet", "to" => "Fleet Security", "from" => "shop", "vm" => "fleet-1", "port" => "https", "ports" => [ "443" ], "protocol" => "TCP" } ])
      access!("fleet", state["state"])
      expect([ row.state, row("web").state ]).to eq(%i[in_place missing])
    end

    it "says what to do where the console can't allow it" do
      PortExposure.create!(instance: fleet, name: "https", ports: [ "443" ], protocol: "TCP")
      Tenant.find_by!(key: "fleet").update_columns(posture: "private")
      expect(row("web").note).to eq("Public: private never takes traffic from public tenants.")
      fleet.update_columns(tenant: "legacy/fleet")
      expect(row.note).to eq("fleet-1 is in a legacy tenant. Allow it in OPNsense.")
      fleet.update_columns(dns_name: "other.example.net")
      expect(row.note).to eq("Its address isn't an instance's here. Allow it on the Network tab.")
      Integration.for("fleet_cmdb").update_columns(settings: { "url" => "https://a b" })
      expect(row.note).to eq("Its address isn't known. Save it in Settings.")
    end

    it "waits for a change of that tenant's rules" do
      PortExposure.create!(instance: fleet, name: "https", ports: [ "443" ], protocol: "TCP")
      open = allow!("fleet", "Debian", state: "proposing")
      aliases!("Debian", "GitHub_content")
      expect(reach("shop", { "fleet_agent" => {} }).busy).to have_attributes(change: open, tenant: have_attributes(key: "fleet"))
    end
  end
end
